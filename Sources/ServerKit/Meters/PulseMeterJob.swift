//
//  PulseMeterJob.swift
//  HomeAutomationServer
//

import Foundation
import HAModels
import Logging
import Shared

/// What the job saw of the device at its last run: the ``JobState`` of a ``PulseMeterJob``.
struct PulseMeterState: Codable, Equatable, Sendable {
    /// When the sample was taken, by the server's clock.
    var observedAt: Date
    /// The pulses since the device's boot at that moment.
    var pulses: Int
    /// The device's uptime at that moment.
    var uptime: TimeInterval
    /// The WiFi signal of that sample, for the log of a later failure.
    var wifiSignal: Double?
    /// When the device rebooted within the last ``PulseMeterJob/rebootWindow``, oldest first.
    var reboots: [Date] = []

    init(observedAt: Date, pulses: Int, uptime: TimeInterval, wifiSignal: Double?, reboots: [Date] = []) {
        self.observedAt = observedAt
        self.pulses = pulses
        self.uptime = uptime
        self.wifiSignal = wifiSignal
        self.reboots = reboots
    }

    /// A state written before a field existed still decodes.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        observedAt = try container.decode(Date.self, forKey: .observedAt)
        pulses = try container.decode(Int.self, forKey: .pulses)
        uptime = try container.decode(TimeInterval.self, forKey: .uptime)
        wifiSignal = try container.decodeIfPresent(Double.self, forKey: .wifiSignal)
        reboots = try container.decodeIfPresent([Date].self, forKey: .reboots) ?? []
    }
}

/// Counts the pulses of a meter's reed contact (a ``PulseSource``) into a cumulative reading, reported as a server-owned
/// number on the home (for the gas meter `.gasMeterReading`) with the origin `.job(name)`.
///
/// The device counts in RAM from 0 at every boot. Per run the job takes one sample and compares it with what it saw last (its
/// ``JobState``, so a server restart forgets nothing):
/// - the same boot, when the uptime did not drop and the count did not drop: the new pulses are the difference; otherwise the
///   device rebooted and the new pulses are the whole count (the pulses between the last sample and the reboot are lost);
/// - with no state (the first run ever, or one that no longer decodes) the run only records the state;
/// - more new pulses than the meter can show in the time since the last sample (``maxRatePerHour`` times the time, plus one
///   pulse) are not added: contact bounce or a broken counter. The run is ``JobOutcome/failed(reason:)``, with a warning in the
///   log, and the state moves on all the same;
/// - otherwise the stored reading plus the pulses times ``unitPerPulse`` is reported. The stored reading, read from the
///   server's current state of the property, is the base on every run, so a reading corrected by hand is counted on from.
///
/// A meter that does not move is healthy: no pulse is no alarm. The job is ``JobOutcome/degraded(reason:)`` (the alert) when the
/// device could not be read for more than ``alertAfterUnreachable`` (counted from the last sample, at the earliest from the
/// server start) or rebooted more than ``rebootLimit`` times within ``rebootWindow`` (the reboots are part of the state, so a
/// server restart forgets none); below that an unreachable device is only ``JobOutcome/failed(reason:)``.
public struct PulseMeterJob: ScheduledJob {
    public let name: String
    public let displayName: String
    public let cadence: Duration
    public let runsAtStart = true
    /// The unit of the reading one pulse stands for (gas meter BK-G4: 0.01 m³).
    public let unitPerPulse: Double
    /// The largest consumption the meter can show, in its unit per hour (gas meter G4: 6 m³/h).
    public let maxRatePerHour: Double

    /// How long a device may stay unreachable before the job is degraded.
    public let alertAfterUnreachable: Duration
    /// How many reboots within ``rebootWindow`` are still fine; one more degrades the job.
    public let rebootLimit: Int
    /// The span the reboots are counted over.
    public let rebootWindow: Duration

    private let key: @Sendable () async -> PropertyKey?
    private let source: any PulseSource
    private let state: JobState
    private let current: @Sendable (PropertyKey) async -> EntityStorageItem?
    private let report: @Sendable (PropertyKey, Value, Origin) async throws -> Bool
    private let logger: Logger

    /// - Parameters:
    ///   - key: The property the reading is stored on, `nil` while the directory does not know it.
    ///   - state: The job's own state, from ``ServerPluginContext/jobState(for:)``.
    public init(name: String,
                displayName: String,
                key: @escaping @Sendable () async -> PropertyKey?,
                source: any PulseSource,
                cadence: Duration = .minutes(1),
                unitPerPulse: Double = 0.01,
                maxRatePerHour: Double = 6,
                alertAfterUnreachable: Duration = .hours(1),
                rebootLimit: Int = 3,
                rebootWindow: Duration = .hours(24),
                state: JobState,
                homeManager: any HomeManagable,
                logger: Logger) {
        self.init(name: name,
                  displayName: displayName,
                  key: key,
                  source: source,
                  cadence: cadence,
                  unitPerPulse: unitPerPulse,
                  maxRatePerHour: maxRatePerHour,
                  alertAfterUnreachable: alertAfterUnreachable,
                  rebootLimit: rebootLimit,
                  rebootWindow: rebootWindow,
                  state: state,
                  current: { try? await homeManager.getCurrentEntity(with: $0) },
                  report: { try await homeManager.report($0, value: $1, origin: $2) },
                  logger: logger)
    }

    init(name: String,
         displayName: String,
         key: @escaping @Sendable () async -> PropertyKey?,
         source: any PulseSource,
         cadence: Duration = .minutes(1),
         unitPerPulse: Double = 0.01,
         maxRatePerHour: Double = 6,
         alertAfterUnreachable: Duration = .hours(1),
         rebootLimit: Int = 3,
         rebootWindow: Duration = .hours(24),
         state: JobState,
         current: @escaping @Sendable (PropertyKey) async -> EntityStorageItem?,
         report: @escaping @Sendable (PropertyKey, Value, Origin) async throws -> Bool,
         logger: Logger) {
        self.name = name
        self.displayName = displayName
        self.cadence = cadence
        self.unitPerPulse = unitPerPulse
        self.maxRatePerHour = maxRatePerHour
        self.alertAfterUnreachable = alertAfterUnreachable
        self.rebootLimit = rebootLimit
        self.rebootWindow = rebootWindow
        self.key = key
        self.source = source
        self.state = state
        self.current = current
        self.report = report
        self.logger = logger
    }

    public func run(_ context: JobRunContext) async throws -> JobOutcome {
        let now = context.plannedAt
        guard let key = await key() else {
            return .failed(reason: "The directory does not know the home of the meter yet")
        }
        let last = await state.load(PulseMeterState.self)
        let sample: PulseSample
        do {
            sample = try await source.sample()
        } catch {
            return unreachable(error, last: last, context: context)
        }
        var seen = PulseMeterState(observedAt: now, pulses: sample.pulses, uptime: sample.uptime, wifiSignal: sample.wifiSignal)
        guard let last else {
            try await state.save(seen)
            return .ok
        }
        let sameBoot = sample.uptime >= last.uptime && sample.pulses >= last.pulses
        let delta = sameBoot ? sample.pulses - last.pulses : sample.pulses
        seen.reboots = last.reboots.filter { $0 > now.addingTimeInterval(-rebootWindow.timeInterval) } + (sameBoot ? [] : [now])
        let hours = max(0, now.timeIntervalSince(last.observedAt)) / 3600
        // The small epsilon keeps a bound that is a whole number of pulses (100.0000000000001) from rejecting that many.
        let bound = Int((maxRatePerHour * hours / unitPerPulse + 1e-6).rounded(.down)) + 1
        guard delta <= bound else {
            logger.warning("The pulse device counted more than the meter can show: not added",
                           metadata: Self.metadata(name, sample, ["pulses": "\(delta)", "bound": "\(bound)"]))
            try await state.save(seen)
            return .failed(reason: "The pulse device counted \(delta) pulses, more than the \(bound) the meter can show since the last run")
        }
        let stored = await current(key).flatMap { item -> Double? in
            guard case .number(let value)? = item.value else { return nil }
            return value
        }
        if stored != nil || delta > 0 {
            _ = try await report(key, .number((stored ?? 0) + Double(delta) * unitPerPulse), .job(name))
        }
        try await state.save(seen)
        if seen.reboots.count > rebootLimit {
            logger.warning("The pulse device reboots too often", metadata: Self.metadata(name, sample, ["reboots": "\(seen.reboots.count)"]))
            return .degraded(reason: "The pulse device rebooted \(seen.reboots.count) times within \(Int(rebootWindow.timeInterval / 3600)) h "
                             + "(limit \(rebootLimit)); uptime \(Int(sample.uptime)) s, WiFi signal \(sample.wifiSignal.map { "\(Int($0)) dBm" } ?? "unknown")")
        }
        return .ok
    }

    /// The device could not be read: failed, degraded once the last sample (at the earliest the server start) is more than
    /// ``alertAfterUnreachable`` ago. The state stays as it is.
    private func unreachable(_ error: any Error, last: PulseMeterState?, context: JobRunContext) -> JobOutcome {
        let since = max(last?.observedAt ?? context.startedAt, context.startedAt)
        logger.warning("The pulse device cannot be read",
                       metadata: ["job": "\(name)", "error": "\(error)",
                                  "uptime": "\(last.map { "\($0.uptime)" } ?? "?")",
                                  "wifiSignal": "\(last?.wifiSignal.map { "\($0)" } ?? "?")"])
        let reason = "The pulse device cannot be read (\(error))"
        if context.plannedAt.timeIntervalSince(since) > alertAfterUnreachable.timeInterval {
            return .degraded(reason: "\(reason) (no sample since \(since.formatted(.iso8601)))")
        }
        return .failed(reason: reason)
    }

    private static func metadata(_ name: String, _ sample: PulseSample, _ more: Logger.Metadata) -> Logger.Metadata {
        ["job": "\(name)", "uptime": "\(sample.uptime)", "wifiSignal": "\(sample.wifiSignal.map { "\($0)" } ?? "?")"]
            .merging(more) { $1 }
    }
}
