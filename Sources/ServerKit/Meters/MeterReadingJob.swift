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
/// Each run asks the device for its latest raw value only (small and quick) and keeps it, with the run's time, in a window
/// in memory (the last ``window``, at least ``rebaseAfter``). After a server start the window is empty; the first run tries
/// once to fill it from the device's log (``MeterSource/history()``, big and slow) and starts empty, with a log at info,
/// when that fails. The cadence must be at least the device's own interval between rounds (5 minutes for the camera):
/// then two runs never read the same round, and ``minOccurrences`` of 2 means two different rounds. A shorter cadence would
/// let one misread round count twice.
///
/// The server judges plausibility itself; the device's own verdict is ignored (its error text is not even read), because a
/// camera misreads a dial the same wrong way again and again, so the wrong value can be the majority of a night. A misread
/// upwards would lock in (every later true reading is then "below"), one downwards is harmless: the real consumption
/// overtakes it. Per run, among the readings of the window (by the server's clock):
/// 1. Only purely numeric raw values count (an unread dial is `N`).
/// 2. A candidate is at least the last stored value and at most that plus ``maxRatePerHour`` times the hours since it was
///    stored. Without a stored value (the very first run) every value is a candidate.
/// 3. The confirmed value is the smallest candidate that occurs at least ``minOccurrences`` times. It is reported (an equal
///    value changes nothing in the store) and the run is ``JobOutcome/ok``: a meter that stands still for months is healthy.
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
    /// How long without an ok run (or since the server start) until a failing job is degraded.
    public let alertAfter: Duration
    /// For how long every reading must be below the stored value to re-base it.
    public let rebaseAfter: Duration

    private let key: @Sendable () async -> PropertyKey?
    private let source: any MeterSource
    private let samples = SampleWindow()
    private let current: @Sendable (PropertyKey) async -> EntityStorageItem?
    private let report: @Sendable (PropertyKey, Value, Origin) async throws -> Bool
    private let logger: Logger

    /// How much shorter than ``rebaseAfter`` the device's log may be and still count as covering it (the device logs every
    /// few minutes and the job runs on its own cadence).
    private static let coverageSlack: TimeInterval = 10 * 60
    /// The device's interval between two rounds (AI-on-the-edge-device default).
    private static let deviceInterval: TimeInterval = 5 * 60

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
                alertAfter: Duration,
                rebaseAfter: Duration = .hours(2),
                homeManager: any HomeManagable,
                logger: Logger) {
        self.init(name: name, displayName: displayName, key: key, source: source, cadence: cadence,
                  maxRatePerHour: maxRatePerHour, window: window, minOccurrences: minOccurrences,
                  alertAfter: alertAfter, rebaseAfter: rebaseAfter,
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
        self.alertAfter = alertAfter
        self.rebaseAfter = rebaseAfter
        self.current = current
        self.report = report
        self.logger = logger
    }

    public func run(_ context: JobRunContext) async throws -> JobOutcome {
        let now = context.plannedAt
        guard let key = await key() else {
            return unconfirmed("The directory does not know the home of the meter yet", context)
        }
        await seedOnce(now: now)
        do {
            samples.add(MeterReading(timestamp: now, raw: try await source.currentRaw()))
        } catch {
            return unconfirmed("The meter device cannot be read: \(error)", context)
        }
        let recent = samples.pruned(olderThan: now.addingTimeInterval(-max(window.timeInterval, rebaseAfter.timeInterval)))
        let windowStart = now.addingTimeInterval(-window.timeInterval)
        let inWindow = recent.filter { $0.timestamp > windowStart }
        let numeric = inWindow.compactMap { Self.number($0.raw) }

        let stored = await current(key).flatMap { item -> (value: Double, at: Date)? in
            guard case .number(let value)? = item.value else { return nil }
            return (value, item.lastReport ?? item.timestamp)
        }
        var candidates = numeric
        if let stored {
            let upper = stored.value + maxRatePerHour * max(0, now.timeIntervalSince(stored.at)) / 3600
            candidates = numeric.filter { $0 >= stored.value && $0 <= upper }
        }
        if let confirmed = smallest(occurringIn: candidates) {
            logger.debug("Meter reading confirmed", metadata: ["job": "\(name)", "value": "\(confirmed)"])
            _ = try await report(key, .number(confirmed), .job(name))
            return .ok
        }
        if let stored, let (base, direction) = rebase(from: stored, recent: recent, now: now) {
            logger.warning("Every reading of the device is outside the bounds of the stored meter reading: re-basing it",
                           metadata: ["job": "\(name)", "old": "\(stored.value)", "new": "\(base)", "direction": "\(direction)"])
            _ = try await report(key, .number(base), .job(name))
            return .ok
        }
        let unread = inWindow.count - numeric.count
        return unconfirmed("No reading confirmed \(minOccurrences) times in the last \(Int(window.timeInterval / 60)) min: "
                           + "\(inWindow.count) readings, \(numeric.count) numeric, \(unread) unread, "
                           + "\(numeric.count - candidates.count) out of range", context)
    }

    /// Fills the empty window from the device's log, once per server start; a failure starts it empty.
    private func seedOnce(now: Date) async {
        guard samples.claimSeeding() else { return }
        do {
            // The device's latest round is the one this run reads next: leave out what is newer than one device interval.
            let span = max(window.timeInterval, rebaseAfter.timeInterval)
            let seeded = try await source.history().filter {
                $0.timestamp > now.addingTimeInterval(-span) && $0.timestamp <= now.addingTimeInterval(-Self.deviceInterval)
            }
            samples.add(seeded)
            logger.info("The meter window starts with the device's log", metadata: ["job": "\(name)", "readings": "\(seeded.count)"])
        } catch {
            logger.info("The meter window starts empty, the device's log could not be read", metadata: ["job": "\(name)", "error": "\(error)"])
        }
    }

    /// The new base when every numeric reading of the last ``rebaseAfter`` is below `stored` or all are above its upper rate
    /// bound, and the device's log covers that span; the smallest value that occurs at least ``minOccurrences`` times, with
    /// the direction (`down` or `up`). `nil` when there is none.
    private func rebase(from stored: (value: Double, at: Date), recent: [MeterReading], now: Date) -> (Double, String)? {
        let span = rebaseAfter.timeInterval
        guard let oldest = recent.map(\.timestamp).min(), oldest <= now.addingTimeInterval(-span + Self.coverageSlack) else { return nil }
        let values = recent.filter { $0.timestamp > now.addingTimeInterval(-span) }.compactMap { Self.number($0.raw) }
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
        return smallest(occurringIn: values).map { ($0, direction) }
    }

    private func smallest(occurringIn values: [Double]) -> Double? {
        var counts: [Double: Int] = [:]
        for value in values { counts[value, default: 0] += 1 }
        return counts.filter { $0.value >= minOccurrences }.keys.min()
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

/// The readings of the window, owned by the job.
private final class SampleWindow: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [MeterReading] = []
    private var seeding = false

    /// `true` for the first caller only.
    func claimSeeding() -> Bool { lock.withLock { defer { seeding = true }; return !seeding } }

    func add(_ reading: MeterReading) { lock.withLock { items.append(reading) } }
    func add(_ readings: [MeterReading]) { lock.withLock { items.append(contentsOf: readings) } }

    /// Drops what is older than `limit` and returns what is left, oldest first.
    func pruned(olderThan limit: Date) -> [MeterReading] {
        lock.withLock {
            items.removeAll { $0.timestamp <= limit }
            return items.sorted { $0.timestamp < $1.timestamp }
        }
    }
}
