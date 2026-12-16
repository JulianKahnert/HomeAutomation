//
//  MeterReadingJob.swift
//  HomeAutomationServer
//

import Foundation
import HAModels
import Logging
import Shared

/// Reads a cumulative meter from a ``MeterSource`` and reports it as a server-owned number (for a gas meter
/// `.gasMeterReading` on the home) with the origin `.job(name)`.
///
/// Each run reads the device's log (``MeterSource/log(since:now:)``, one line per device round with the device's own
/// timestamp, so nothing is counted twice whatever the cadence) and rebuilds the window from it: the rows of the last
/// ``window`` (at least ``rebaseAfter``) by the device's clock, which is checked against the server's (after a reboot the
/// device says 1970). The last good log stays in memory. When the log cannot be fetched (the ESP32 is slow, or busy while it
/// reboots), the run asks for the device's latest raw value instead (``MeterSource/currentRaw()``, tiny) and adds it, stamped
/// with the run's time, to the rows of the last good log. Such a fallback sample may be a round that a later log carries too,
/// so it counts toward ``minOccurrences`` only together with at least one occurrence of the same value from the log; two
/// fallback samples alone never confirm a value. As soon as the log can be fetched again the window is rebuilt from the log
/// alone and the fallback samples are dropped. With neither, the run fails.
///
/// The server judges plausibility itself; the device's own verdict is ignored (its error text is not even read), because a
/// camera misreads a dial the same wrong way again and again, so the wrong value can be the majority of a night. A misread
/// upwards would lock in (every later true reading is then "below"), one downwards is harmless: the real consumption
/// overtakes it. Per run, among the readings of the window (by the server's clock):
/// 1. Only purely numeric raw values count (an unread dial is `N`).
/// 2. A candidate is at least the last stored value and at most that plus ``maxRatePerHour`` times the hours since it was
///    stored. Without a stored value (the very first run) every value is a candidate.
/// 3. A candidate is confirmed in one of two ways. Standing meter: the smallest candidate that occurs at least
///    ``minOccurrences`` times. Running meter, where no value repeats: the highest candidate from the log that starts a
///    chain of ``minRisingReadings`` strictly rising readings, each step within ``maxRatePerHour``; misreads in between are
///    skipped. The higher of the two is reported (an equal value changes nothing in the store) and the run is
///    ``JobOutcome/ok``: a meter that stands still for months is healthy.
/// 4. With no confirmed value nothing is stored. If for ``rebaseAfter`` every numeric reading of the device is outside the
///    bounds of rule 2, all below the stored value or all above the upper bound, that value was a misread (or a placeholder
///    the device logged at its start, or the meter was replaced): the smallest value occurring at least
///    ``minOccurrences`` times in that span becomes the new base, with a warning naming the direction, and the run is ok.
///    No stored row is ever deleted.
/// 5. Otherwise the run is ``JobOutcome/failed(reason:)``, and ``JobOutcome/degraded(reason:)`` (the alert) once the last ok
///    run, or the server start, is more than ``alertAfter`` ago. A device that cannot be read is treated the same way.
///
/// The stored value and its time come from the server's current state of the property (loaded from the database at the
/// start, so a restart does not forget them). The reading carries the server's time, never the device's.
public struct MeterReadingJob: ScheduledJob {
    public let name: String
    public let displayName: String
    public let cadence: Duration
    public let runsAtStart = true
    /// The largest consumption the meter can show, in its unit per hour (gas meter G4: 6 m³/h).
    public let maxRatePerHour: Double
    /// How far back the readings count for a confirmation.
    public let window: Duration
    /// How often a value must occur in the window to be confirmed.
    public let minOccurrences: Int
    /// How many strictly rising readings confirm the first of them while the meter is running.
    public let minRisingReadings: Int
    /// How long without an ok run (or since the server start) until a failing job is degraded.
    public let alertAfter: Duration
    /// For how long every reading must be below the stored value to re-base it.
    public let rebaseAfter: Duration

    private let key: @Sendable () async -> PropertyKey?
    private let source: any MeterSource
    private let rows = LogRows()
    private let current: @Sendable (PropertyKey) async -> EntityStorageItem?
    private let report: @Sendable (PropertyKey, Value, Origin) async throws -> Bool
    private let logger: Logger

    /// How much shorter than ``rebaseAfter`` the device's log may be and still count as covering it (the device logs every
    /// few minutes and the job runs on its own cadence).
    private static let coverageSlack: TimeInterval = 10 * 60
    /// The device's clock may run a little ahead of the server's.
    private static let clockTolerance: TimeInterval = 10 * 60

    /// - Parameters:
    ///   - key: The property the reading is stored on, `nil` while the directory does not know it.
    public init(name: String,
                displayName: String,
                key: @escaping @Sendable () async -> PropertyKey?,
                source: any MeterSource,
                cadence: Duration,
                maxRatePerHour: Double,
                window: Duration = .hours(3),
                minOccurrences: Int = 2,
                minRisingReadings: Int = 5,
                alertAfter: Duration,
                rebaseAfter: Duration = .hours(2),
                homeManager: any HomeManagable,
                logger: Logger) {
        self.init(name: name,
                  displayName: displayName,
                  key: key,
                  source: source,
                  cadence: cadence,
                  maxRatePerHour: maxRatePerHour,
                  window: window,
                  minOccurrences: minOccurrences,
                  minRisingReadings: minRisingReadings,
                  alertAfter: alertAfter,
                  rebaseAfter: rebaseAfter,
                  current: { try? await homeManager.getCurrentEntity(with: $0) },
                  report: { try await homeManager.report($0, value: $1, origin: $2) },
                  logger: logger)
    }

    init(name: String,
         displayName: String,
         key: @escaping @Sendable () async -> PropertyKey?,
         source: any MeterSource,
         cadence: Duration,
         maxRatePerHour: Double,
         window: Duration = .hours(3),
         minOccurrences: Int = 2,
         minRisingReadings: Int = 5,
         alertAfter: Duration,
         rebaseAfter: Duration = .hours(2),
         current: @escaping @Sendable (PropertyKey) async -> EntityStorageItem?,
         report: @escaping @Sendable (PropertyKey, Value, Origin) async throws -> Bool,
         logger: Logger) {
        self.name = name
        self.displayName = displayName
        self.key = key
        self.source = source
        self.cadence = cadence
        self.maxRatePerHour = maxRatePerHour
        self.window = window
        self.minOccurrences = minOccurrences
        self.minRisingReadings = minRisingReadings
        self.alertAfter = alertAfter
        self.rebaseAfter = rebaseAfter
        self.current = current
        self.report = report
        self.logger = logger
    }

    /// A one-line cause for a failed device request: what happened and to which URL, without Foundation's nested `UserInfo` dump.
    static func summary(of error: Error) -> String {
        guard let urlError = error as? URLError else { return "\(error)" }
        let what: String
        switch urlError.code {
        case .cannotConnectToHost: what = "connection refused"
        case .timedOut: what = "timed out"
        case .cannotFindHost, .dnsLookupFailed: what = "host not found"
        case .notConnectedToInternet, .networkConnectionLost: what = "network unreachable"
        default: what = "\(urlError.localizedDescription) (code \(urlError.code.rawValue))"
        }
        guard let url = urlError.failingURL else { return what }
        return "\(url.host ?? "?")\(url.path): \(what)"
    }

    public func run(_ context: JobRunContext) async throws -> JobOutcome {
        let now = context.plannedAt
        guard let key = await key() else {
            return unconfirmed("The directory does not know the home of the meter yet", context)
        }
        let windowStart = now.addingTimeInterval(-window.timeInterval)
        let spanStart = now.addingTimeInterval(-max(window.timeInterval, rebaseAfter.timeInterval))
        let recent: [Sample]
        do {
            let log = try await source.log(since: spanStart, now: now)
            // The device's date is only trusted when it is close to the server's: it says 1970 after a reboot.
            recent = rows.replace(with: log.filter { $0.timestamp > spanStart && $0.timestamp <= now.addingTimeInterval(Self.clockTolerance) },
                                  keeping: spanStart)
        } catch let logError {
            do {
                let raw = try await source.currentRaw()
                logger.debug("The meter log could not be read, using the current value", metadata: ["job": "\(name)", "error": "\(logError)"])
                recent = rows.addFallback(MeterReading(timestamp: now, raw: raw), keeping: spanStart)
            } catch {
                return unconfirmed("The meter device cannot be read (\(Self.summary(of: logError)); \(Self.summary(of: error)))", context)
            }
        }
        let inWindow = recent.filter { $0.timestamp > windowStart }
        let numeric = inWindow.filter { Self.number($0.raw) != nil }

        let stored = await current(key).flatMap { item -> (value: Double, at: Date)? in
            guard case .number(let value)? = item.value else { return nil }
            return (value, item.lastReport ?? item.timestamp)
        }
        var candidates = numeric
        if let stored {
            let upper = stored.value + maxRatePerHour * max(0, now.timeIntervalSince(stored.at)) / 3600
            // Follow-up: replace the force unwraps by a compactMap that carries the parsed number -- `numeric` only holds
            // readings with a number, and a lint fix must not change the code path.
            // swiftlint:disable:next force_unwrapping
            candidates = numeric.filter { Self.number($0.raw)! >= stored.value && Self.number($0.raw)! <= upper }
        }
        if let confirmed = [smallest(occurringIn: candidates), highestRising(in: candidates)].compactMap({ $0 }).max() {
            logger.debug("Meter reading confirmed", metadata: ["job": "\(name)", "value": "\(confirmed)"])
            _ = try await report(key, .number(confirmed), .job(name))
            return .succeeded
        }
        if let stored, let (base, direction) = rebase(from: stored, recent: recent, now: now) {
            logger.warning("Every reading of the device is outside the bounds of the stored meter reading: re-basing it",
                           metadata: ["job": "\(name)", "old": "\(stored.value)", "new": "\(base)", "direction": "\(direction)"])
            _ = try await report(key, .number(base), .job(name))
            return .succeeded
        }
        let unread = inWindow.count - numeric.count
        return unconfirmed("No reading confirmed (\(minOccurrences) equal or \(minRisingReadings) rising) in the last \(Int(window.timeInterval / 60)) min: "
                           + "\(inWindow.count) readings, \(numeric.count) numeric, \(unread) unread, "
                           + "\(numeric.count - candidates.count) out of range", context)
    }

    /// The new base when every numeric reading of the last ``rebaseAfter`` is below `stored` or all are above its upper rate
    /// bound, and the device's log covers that span; the smallest value that occurs at least ``minOccurrences`` times, with
    /// the direction (`down` or `up`). `nil` when there is none.
    private func rebase(from stored: (value: Double, at: Date), recent: [Sample], now: Date) -> (Double, String)? {
        let span = rebaseAfter.timeInterval
        guard let oldest = recent.map(\.timestamp).min(), oldest <= now.addingTimeInterval(-span + Self.coverageSlack) else { return nil }
        let samples = recent.filter { $0.timestamp > now.addingTimeInterval(-span) && Self.number($0.raw) != nil }
        let values = samples.compactMap { Self.number($0.raw) }
        guard values.count >= minOccurrences else { return nil }
        let upper = stored.value + maxRatePerHour * max(0, now.timeIntervalSince(stored.at)) / 3600
        let direction: String
        if values.allSatisfy({ $0 < stored.value }) {
            direction = "down"
        } else if values.allSatisfy({ $0 > upper }) {
            direction = "up"
        } else {
            return nil
        }
        return smallest(occurringIn: samples).map { ($0, direction) }
    }

    /// The smallest value that occurs at least ``minOccurrences`` times; fallback samples count only when the log has the
    /// value too.
    private func smallest(occurringIn samples: [Sample]) -> Double? {
        var fromLog: [Double: Int] = [:]
        var fallback: [Double: Int] = [:]
        for sample in samples {
            guard let value = Self.number(sample.raw) else { continue }
            if sample.fromLog { fromLog[value, default: 0] += 1 } else { fallback[value, default: 0] += 1 }
        }
        return fromLog.filter { $0.value + (fallback[$0.key] ?? 0) >= minOccurrences }.keys.min()
    }

    /// The highest value from the log that starts a chain of at least ``minRisingReadings`` strictly rising readings, each
    /// reachable from the one before within ``maxRatePerHour``. `samples` are ordered by time.
    private func highestRising(in samples: [Sample]) -> Double? {
        let readings = samples.filter(\.fromLog).compactMap { sample in
            Self.number(sample.raw).map { (at: sample.timestamp, value: $0) }
        }
        var lengths = Array(repeating: 1, count: readings.count)
        for start in readings.indices.reversed() {
            for next in readings.indices.dropFirst(start + 1) {
                let rise = readings[next].value - readings[start].value
                let hours = readings[next].at.timeIntervalSince(readings[start].at) / 3600
                if rise > 0, rise <= maxRatePerHour * hours {
                    lengths[start] = max(lengths[start], lengths[next] + 1)
                }
            }
        }
        return readings.indices.filter { lengths[$0] >= minRisingReadings }.map { readings[$0].value }.max()
    }

    /// Nothing was confirmed: failed, or degraded once the last ok run (or the start) is more than ``alertAfter`` ago.
    private func unconfirmed(_ reason: String, _ context: JobRunContext) -> JobOutcome {
        let since = context.lastSuccessAt ?? context.startedAt
        if context.plannedAt.timeIntervalSince(since) > alertAfter.timeInterval {
            return .degraded(reason: "\(reason) (no valid reading since \(since.formatted(.iso8601)))")
        }
        return .failed(reason: reason)
    }

    private static func number(_ raw: String) -> Double? {
        isNumeric(raw) ? Double(raw) : nil
    }

    /// Digits with at most one decimal point: no sign, no exponent, no unread dial (`N`).
    static func isNumeric(_ text: String) -> Bool {
        guard !text.isEmpty, text.contains(where: \.isASCII), text.filter({ $0 == "." }).count <= 1 else { return false }
        return text.allSatisfy { $0.isASCII && ($0.isNumber || $0 == ".") } && text.contains { $0.isNumber }
    }
}

/// One reading of the window: a row of the device's log, or a fallback sample of the current value.
struct Sample: Sendable {
    let timestamp: Date
    let raw: String
    let fromLog: Bool
}

/// The rows of the last good log and the fallback samples since, owned by the job.
private final class LogRows: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [MeterReading] = []
    private var fallback: [MeterReading] = []

    /// A good log replaces everything, fallback samples included.
    func replace(with readings: [MeterReading], keeping start: Date) -> [Sample] {
        lock.withLock {
            log = readings
            fallback = []
            return samples(after: start)
        }
    }

    func addFallback(_ reading: MeterReading, keeping start: Date) -> [Sample] {
        lock.withLock {
            fallback.append(reading)
            return samples(after: start)
        }
    }

    private func samples(after start: Date) -> [Sample] {
        log.removeAll { $0.timestamp <= start }
        fallback.removeAll { $0.timestamp <= start }
        return (log.map { Sample(timestamp: $0.timestamp, raw: $0.raw, fromLog: true) }
                + fallback.map { Sample(timestamp: $0.timestamp, raw: $0.raw, fromLog: false) }).sorted { $0.timestamp < $1.timestamp }
    }
}
