//
//  PulseMeterJobTests.swift
//  HomeAutomation
//

import Foundation
@testable import HAModels
import Logging
@testable import ServerKit
import Testing

private actor PulseReports {
    private(set) var items: [(PropertyKey, Value, Origin)] = []
    private(set) var stored: Double?

    init(stored: Double?) { self.stored = stored }

    func add(_ key: PropertyKey, _ value: Value, _ origin: Origin) {
        items.append((key, value, origin))
        if case .number(let number) = value { stored = number }
    }

    /// A reading written by hand into the database (a correction).
    func correct(to value: Double) { stored = value }
}

private final class PulseLogCollector: LogHandler, @unchecked Sendable {
    private let lock = NSLock()
    private var levels: [Logger.Level] = []
    var warnings: Int { lock.withLock { levels.filter { $0 == .warning }.count } }
    var metadata: Logger.Metadata = [:]
    var logLevel: Logger.Level = .trace
    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }
    func log(event: LogEvent) { lock.withLock { levels.append(event.level) } }
}

/// The device: answers what the test says, or is unreachable.
private final class PulseFakeSource: PulseSource, @unchecked Sendable {
    private let lock = NSLock()
    private var answer: Result<PulseSample, any Error> = .failure(Offline())
    struct Offline: Error {}

    func set(pulses: Int, uptime: TimeInterval, wifi: Double? = -60) {
        lock.withLock { answer = .success(PulseSample(pulses: pulses, uptime: uptime, wifiSignal: wifi)) }
    }

    func setUnreachable() { lock.withLock { answer = .failure(Offline()) } }

    func sample() async throws -> PulseSample { try lock.withLock { try answer.get() } }
}

/// One job over a fake device, an in-memory reading store and an in-memory job state; `restart()` builds a new job over the
/// same state storage, as a server restart does.
private final class PulseRig: @unchecked Sendable {
    static let key = PropertyKey(home: HomeID(UUID()), type: .gasMeterReading)
    static let start = Date(timeIntervalSince1970: 1_800_000_000)

    let source = PulseFakeSource()
    let reports: PulseReports
    let storage = InMemoryJobStateStorage()
    let logs = PulseLogCollector()
    private(set) var job: PulseMeterJob
    var now = PulseRig.start
    private var lastSuccessAt: Date?
    private var failures = 0

    init(stored: Double? = 44_000) {
        let reports = PulseReports(stored: stored)
        self.reports = reports
        job = PulseRig.makeJob(source: source, reports: reports, storage: storage, logger: Logger(label: "test", factory: { [logs] _ in logs }))
    }

    private static func makeJob(source: PulseFakeSource, reports: PulseReports, storage: InMemoryJobStateStorage, logger: Logger) -> PulseMeterJob {
        PulseMeterJob(name: "gas",
                      displayName: "Gaszähler",
                      key: { key },
                      source: source,
                      cadence: .minutes(1),
                      state: JobState(jobName: "gas", storage: storage),
                      current: { key in
                          await reports.stored.map { EntityStorageItem(key: key, timestamp: start, uncheckedValue: .number($0), origin: .job("gas"), lastReport: start) }
                      },
                      report: { await reports.add($0, $1, $2); return true },
                      logger: logger)
    }

    func restart() {
        job = PulseRig.makeJob(source: source, reports: reports, storage: storage, logger: Logger(label: "test", factory: { [logs] _ in logs }))
    }

    /// A run one minute after the last one (or `after` later) with the device at `pulses` and `uptime`.
    @discardableResult
    func run(pulses: Int, uptime: TimeInterval, after: TimeInterval = 60) async throws -> JobOutcome {
        now = now.addingTimeInterval(after)
        source.set(pulses: pulses, uptime: uptime)
        return try await run()
    }

    @discardableResult
    func run() async throws -> JobOutcome {
        let outcome = try await job.run(JobRunContext(plannedAt: now, lastSuccessAt: lastSuccessAt, consecutiveFailures: failures, startedAt: PulseRig.start))
        if outcome == .ok { lastSuccessAt = now; failures = 0 } else { failures += 1 }
        return outcome
    }

    var stored: Double? { get async { await reports.stored } }
}

@Suite("Pulse meter job")
struct PulseMeterJobTests {
    @Test("The first run only records the device state and stores nothing")
    func firstRun() async throws {
        let rig = PulseRig()
        #expect(try await rig.run(pulses: 500, uptime: 1000) == .ok)
        #expect(await rig.reports.items.isEmpty)
        #expect(await rig.stored == 44_000)
    }

    @Test("In the same boot the new pulses times 0.01 m³ are added, with the origin of the job")
    func steadyCounting() async throws {
        let rig = PulseRig()
        try await rig.run(pulses: 500, uptime: 1000)
        #expect(try await rig.run(pulses: 503, uptime: 1060) == .ok)
        let report = try #require(await rig.reports.items.last)
        #expect(report.0 == PulseRig.key)
        #expect(report.2 == .job("gas"))
        guard case .number(let value) = report.1 else { Issue.record("not a number"); return }
        #expect(abs(value - 44_000.03) < 1e-9)
        try await rig.run(pulses: 504, uptime: 1120)
        #expect(abs(try #require(await rig.stored) - 44_000.04) < 1e-9)
    }

    @Test("A standing meter is ok and the reading stays")
    func standingMeter() async throws {
        let rig = PulseRig()
        try await rig.run(pulses: 500, uptime: 1000)
        for minute in 1...5 {
            #expect(try await rig.run(pulses: 500, uptime: 1000 + Double(minute) * 60) == .ok)
        }
        #expect(await rig.stored == 44_000)
    }

    @Test("After a device reboot the count since the boot is added in full")
    func deviceReboot() async throws {
        let rig = PulseRig()
        try await rig.run(pulses: 500, uptime: 1000)
        // The count and the uptime dropped: a new boot, 4 pulses since.
        try await rig.run(pulses: 4, uptime: 50)
        #expect(abs(try #require(await rig.stored) - 44_000.04) < 1e-9)
        // A reboot that has counted the same or more than before is told by the uptime alone.
        try await rig.run(pulses: 6, uptime: 20)
        #expect(abs(try #require(await rig.stored) - 44_000.10) < 1e-9)
    }

    @Test("A server restart loses no pulse: the state comes from the storage")
    func serverRestart() async throws {
        let rig = PulseRig()
        try await rig.run(pulses: 500, uptime: 1000)
        rig.restart()
        try await rig.run(pulses: 507, uptime: 1060)
        #expect(abs(try #require(await rig.stored) - 44_000.07) < 1e-9)
    }

    @Test("A jump above the maximum rate is not added, the run fails with a warning, the state moves on")
    func rateBound() async throws {
        let rig = PulseRig()
        try await rig.run(pulses: 500, uptime: 1000)
        // 6 m³/h for one minute are 10 pulses, plus one: 11 pass, 12 do not.
        #expect(try await rig.run(pulses: 511, uptime: 1060) == .ok)
        let outcome = try await rig.run(pulses: 523, uptime: 1120)
        guard case .failed = outcome else { Issue.record("expected failed, got \(outcome)"); return }
        #expect(abs(try #require(await rig.stored) - 44_000.11) < 1e-9)
        #expect(rig.logs.warnings == 1)
        // The state moved on: the next minute counts from 523.
        #expect(try await rig.run(pulses: 525, uptime: 1180) == .ok)
        #expect(abs(try #require(await rig.stored) - 44_000.13) < 1e-9)
    }

    @Test("The bound grows with the time since the last run")
    func rateBoundOverALongerGap() async throws {
        let rig = PulseRig()
        try await rig.run(pulses: 0, uptime: 100)
        // 10 minutes: 100 pulses plus one at most.
        #expect(try await rig.run(pulses: 101, uptime: 700, after: 600) == .ok)
    }

    @Test("A reading corrected by hand is the new base")
    func correction() async throws {
        let rig = PulseRig()
        try await rig.run(pulses: 500, uptime: 1000)
        await rig.reports.correct(to: 45_123.45)
        try await rig.run(pulses: 502, uptime: 1060)
        #expect(abs(try #require(await rig.stored) - 45_123.47) < 1e-9)
    }

    @Test("An unreachable device is a failed run and changes neither the reading nor the state")
    func unreachable() async throws {
        let rig = PulseRig()
        try await rig.run(pulses: 500, uptime: 1000)
        rig.source.setUnreachable()
        rig.now = rig.now.addingTimeInterval(60)
        guard case .failed = try await rig.run() else { Issue.record("expected failed"); return }
        #expect(await rig.reports.items.isEmpty)
        try await rig.run(pulses: 502, uptime: 1120)
        #expect(abs(try #require(await rig.stored) - 44_000.02) < 1e-9)
    }

    @Test("A state that no longer decodes is a first run")
    func undecodableState() async throws {
        let rig = PulseRig()
        try await JobState(jobName: "gas", storage: rig.storage).save(["old": "shape"])
        #expect(try await rig.run(pulses: 500, uptime: 1000) == .ok)
        #expect(await rig.reports.items.isEmpty)
    }
}

@Suite("ESPHome pulse source")
struct ESPHomePulseSourceTests {
    private static func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name).json"))
    }

    @Test("The answers of ESPHome's REST web server give pulses, uptime and signal")
    func parsing() throws {
        let sample = try ESPHomePulseSource.sample(pulses: Self.fixture("esphome-gas-pulses"),
                                                   uptime: Self.fixture("esphome-uptime"),
                                                   wifiSignal: Self.fixture("esphome-wifi-signal"))
        #expect(sample == PulseSample(pulses: 4218, uptime: 86_412.5, wifiSignal: -61))
    }

    @Test("The signal is optional")
    func missingSignal() throws {
        let sample = try ESPHomePulseSource.sample(pulses: Self.fixture("esphome-gas-pulses"),
                                                   uptime: Self.fixture("esphome-uptime"),
                                                   wifiSignal: nil)
        #expect(sample.wifiSignal == nil)
    }

    @Test("A malformed answer is an error", arguments: [
        "not json", "{}", #"{"value":"NaN"}"#, #"{"value":-3}"#, #"{"value":1.5}"#
    ])
    func malformed(_ text: String) throws {
        #expect(throws: (any Error).self) {
            try ESPHomePulseSource.sample(pulses: Data(text.utf8), uptime: Self.fixture("esphome-uptime"), wifiSignal: nil)
        }
    }

    @Test("A device that cannot be reached is an error")
    func unreachable() async throws {
        let source = ESPHomePulseSource(url: try #require(URL(string: "http://127.0.0.1:1")), timeout: 2)
        await #expect(throws: (any Error).self) { try await source.sample() }
    }

    @Test("The entities are read at /sensor/<name>")
    func paths() throws {
        let source = ESPHomePulseSource(url: try #require(URL(string: "http://gas.local")))
        #expect(source.endpoints.map(\.absoluteString) == ["http://gas.local/sensor/gas_pulses", "http://gas.local/sensor/uptime", "http://gas.local/sensor/wifi_signal"])
    }
}
