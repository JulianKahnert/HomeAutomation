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
/// A meter that does not move is healthy: no pulse is no alarm.
public struct PulseMeterJob: ScheduledJob {
    public let name: String
    public let displayName: String
    public let cadence: Duration
    public let runsAtStart = true
    /// The unit of the reading one pulse stands for (gas meter BK-G4: 0.01 m³).
    public let unitPerPulse: Double
    /// The largest consumption the meter can show, in its unit per hour (gas meter G4: 6 m³/h).
    public let maxRatePerHour: Double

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
         state: JobState,
         current: @escaping @Sendable (PropertyKey) async -> EntityStorageItem?,
         report: @escaping @Sendable (PropertyKey, Value, Origin) async throws -> Bool,
         logger: Logger) {
        self.name = name
        self.displayName = displayName
        self.cadence = cadence
        self.unitPerPulse = unitPerPulse
        self.maxRatePerHour = maxRatePerHour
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
        let sample: PulseSample
        do {
            sample = try await source.sample()
        } catch {
            return .failed(reason: "The pulse device cannot be read (\(error))")
        }
        let seen = PulseMeterState(observedAt: now, pulses: sample.pulses, uptime: sample.uptime)
        guard let last = await state.load(PulseMeterState.self) else {
            try await state.save(seen)
            return .ok
        }
        let sameBoot = sample.uptime >= last.uptime && sample.pulses >= last.pulses
        let delta = sameBoot ? sample.pulses - last.pulses : sample.pulses
        let hours = max(0, now.timeIntervalSince(last.observedAt)) / 3600
        // The small epsilon keeps a bound that is a whole number of pulses (100.0000000000001) from rejecting that many.
        let bound = Int((maxRatePerHour * hours / unitPerPulse + 1e-6).rounded(.down)) + 1
        guard delta <= bound else {
            logger.warning("The pulse device counted more than the meter can show: not added",
                           metadata: ["job": "\(name)", "pulses": "\(delta)", "bound": "\(bound)",
                                      "uptime": "\(sample.uptime)", "wifiSignal": "\(sample.wifiSignal.map { "\($0)" } ?? "?")"])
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
        return .ok
    }
}
