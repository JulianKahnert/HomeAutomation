//
//  MeterReadingJobTests.swift
//  HomeAutomation
//

import Foundation
@testable import HAModels
import Logging
@testable import ServerKit
import Testing

private actor Store {
    var reports: [(PropertyKey, Value, Origin)] = []
    func add(_ key: PropertyKey, _ value: Value, _ origin: Origin) { reports.append((key, value, origin)) }
}

private final class LogCollector: LogHandler, @unchecked Sendable {
    struct Entry { let level: Logger.Level; let message: String; let metadata: Logger.Metadata }
    private let lock = NSLock()
    private var stored: [Entry] = []
    var entries: [Entry] { lock.withLock { stored } }
    var metadata: Logger.Metadata = [:]
    var logLevel: Logger.Level = .trace
    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }
    func log(event: LogEvent) {
        lock.withLock { stored.append(Entry(level: event.level, message: "\(event.message)", metadata: event.metadata ?? [:])) }
    }
}

/// The device at a moment: `/data` answers its log of today (and yesterday's file when asked for), `/json` the raw value of its
/// latest round.
private final class ReplaySource: MeterSource, @unchecked Sendable {
    private let lock = NSLock()
    private var all: [MeterReading]
    private var now: Date = .distantPast
    private var failing = false
    private var logFails = false
    private let daysBack: Int
    private(set) var asks: [(since: Date, now: Date)] = []

    /// - Parameter daysBack: 0: the device has no file of yesterday.
    init(_ readings: [MeterReading], daysBack: Int = 1) { all = readings; self.daysBack = daysBack }

    func set(now: Date, failing: Bool = false, logFails: Bool = false) {
        lock.withLock { self.now = now; self.failing = failing; self.logFails = logFails }
    }

    private struct Offline: Error {}

    /// `/data` holds today's log of the device, which sits in UTC+1 in December.
    private static func day(_ date: Date) -> Int { Int(((date.timeIntervalSince1970 + 3600) / 86_400).rounded(.down)) }

    private func visible(includingYesterday: Bool) throws -> [MeterReading] {
        let (now, failing, all) = lock.withLock { (self.now, self.failing, self.all) }
        if failing { throw Offline() }
        let first = Self.day(now) - (includingYesterday ? 1 : 0)
        return all.filter { $0.timestamp <= now && (first...Self.day(now)).contains(Self.day($0.timestamp)) }
    }

    func log(since: Date, now: Date) async throws -> [MeterReading] {
        let logFails = lock.withLock { asks.append((since, now)); return self.logFails }
        if logFails { throw Offline() }
        let midnight = Date(timeIntervalSince1970: Double(Self.day(now)) * 86_400 - 3600)
        return try visible(includingYesterday: daysBack >= 1 && since < midnight)
    }

    func currentRaw() async throws -> String {
        guard let latest = try visible(includingYesterday: true).max(by: { $0.timestamp < $1.timestamp }) else { throw Offline() }
        return latest.raw
    }
}

/// What the home manager holds of the meter property, and what the job reported.
private final class MeterStore: @unchecked Sendable {
    private let lock = NSLock()
    private var item: EntityStorageItem?
    private(set) var series: [Double] = []
    var now: Date = .distantPast

    init(start: Double? = nil, at date: Date = .distantPast, key: PropertyKey) {
        if let start {
            item = EntityStorageItem(key: key, timestamp: date, uncheckedValue: .number(start), origin: .job("gas"), lastReport: date)
            series = [start]
        }
    }

    func firstReport(of value: Double) -> Date? { lock.withLock { reportTimes[value] } }
    private var reportTimes: [Double: Date] = [:]

    var stored: Double? { lock.withLock { if case .number(let value)? = item?.value { value } else { nil } } }

    func current(_ key: PropertyKey) -> EntityStorageItem? { lock.withLock { item } }

    func report(_ key: PropertyKey, _ value: Value, _ origin: Origin) -> Bool {
        lock.withLock {
            guard case .number(let number) = value else { return false }
            if case .number(let old)? = item?.value, old == number {
                item?.lastReport = now
                return false
            }
            item = EntityStorageItem(key: key, timestamp: now, uncheckedValue: value, origin: origin, lastReport: now)
            series.append(number)
            reportTimes[number] = reportTimes[number] ?? now
            return true
        }
    }
}

/// Plays the scheduler's part: the context of every run.
private final class Replay: @unchecked Sendable {
    let source: ReplaySource
    let store: MeterStore
    let job: MeterReadingJob
    let startedAt: Date
    private(set) var lastSuccessAt: Date?
    private(set) var failures = 0
    private(set) var outcomes: [(Date, JobOutcome)] = []

    init(readings: [MeterReading], startedAt: Date, stored: Double?, window: Duration = .hours(3), daysBack: Int = 1, key: PropertyKey, logger: Logger = Logger(label: "test")) {
        source = ReplaySource(readings, daysBack: daysBack)
        store = MeterStore(start: stored, at: startedAt, key: key)
        self.startedAt = startedAt
        let store = store
        job = MeterReadingJob(name: "gas",
                              displayName: "Gaszähler",
                              key: { key },
                              source: source,
                              cadence: .minutes(10),
                              maxRatePerHour: 6,
                              window: window,
                              minOccurrences: 2,
                              alertAfter: .hours(6),
                              rebaseAfter: .hours(2),
                              current: { store.current($0) },
                              report: { store.report($0, $1, $2) },
                              logger: logger)
    }

    @discardableResult
    func run(at now: Date, deviceFailing: Bool = false, logFails: Bool = false) async throws -> JobOutcome {
        source.set(now: now, failing: deviceFailing, logFails: logFails)
        store.now = now
        let outcome = try await job.run(JobRunContext(plannedAt: now, lastSuccessAt: lastSuccessAt, consecutiveFailures: failures, startedAt: startedAt))
        outcomes.append((now, outcome))
        if outcome == .succeeded { lastSuccessAt = now; failures = 0 } else { failures += 1 }
        return outcome
    }

    /// Runs every 10 minutes from `from` to `to`, both included.
    func run(from: Date, to: Date) async throws {
        var now = from
        while now <= to {
            try await run(at: now)
            now = now.addingTimeInterval(600)
        }
    }

    func degradedCount() -> Int { outcomes.filter { if case .degraded = $0.1 { true } else { false } }.count }
}

private func fixture(_ name: String) throws -> [MeterReading] {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name).csv")
    return AIOnTheEdgeSource.parse(csv: try String(contentsOf: url, encoding: .utf8))
}

// Follow-up: make `date(_:)` throw (XCTUnwrap-style) -- the force unwrap traps on an unparsable fixture, and a lint fix must not change that.
// `2026-12-09T18:30:00+0100`.
// swiftlint:disable:next force_unwrapping
private func date(_ text: String) -> Date { AIOnTheEdgeSource.date(of: Substring(text))! }

struct MeterReadingJobTests {
    private static let key = PropertyKey(home: HomeID(UUID()), type: .gasMeterReading)
    private static let now = date("2026-12-09T12:00:00+0100")

    private static func context(now: Date = now, lastSuccessAt: Date? = nil, failures: Int = 0, startedAt: Date? = nil) -> JobRunContext {
        JobRunContext(plannedAt: now, lastSuccessAt: lastSuccessAt, consecutiveFailures: failures, startedAt: startedAt ?? now.addingTimeInterval(-3600))
    }

    /// Readings every 5 minutes ending at `now`, newest last; `values` are the raw texts, oldest first.
    private static func readings(_ values: [String], endingAt end: Date = now) -> [MeterReading] {
        values.enumerated().map { MeterReading(timestamp: end.addingTimeInterval(-Double(values.count - 1 - $0.offset) * 300), raw: $0.element) }
    }

    private static func job(_ values: [String],
                            stored: Double? = nil,
                            storedAt: Date? = nil,
                            store: Store = Store(),
                            alertAfter: Duration = .hours(6),
                            logger: Logger = Logger(label: "test")) -> (MeterReadingJob, Store) {
        let item = stored.map { EntityStorageItem(key: key, timestamp: storedAt ?? now.addingTimeInterval(-600), uncheckedValue: .number($0), origin: .job("gas"), lastReport: storedAt ?? now.addingTimeInterval(-600)) }
        let job = MeterReadingJob(name: "gas",
                                  displayName: "Gaszähler",
                                  key: { key },
                                  source: ListSource(readings: readings(values)),
                                  cadence: .minutes(10),
                                  maxRatePerHour: 6,
                                  alertAfter: alertAfter,
                                  current: { _ in item },
                                  report: { await store.add($0, $1, $2); return true },
                                  logger: logger)
        return (job, store)
    }

    // MARK: parsing

    private static let csv = """
    2026-12-08T16:44:16+0100,main,44313.319,44313.321,44313.321,-0.000000,0.000,no error,4.0,4.1,3.0,1.0,3.0,3.5,1.2,9.6
    2026-12-08T16:49:16+0100,main,44313.519,,44313.321,,0.000,Rate too high - Read: 44313.519 - Pre: 44313.321 - Rate: 0.198,4.0,4.1,3.0,1.0,3.0,5.5,1.6,9.6
    2026-12-08T15:30:31+0100,other,12.5,,0,,0,no error,1.0
    2026-12-08T15:30:31+0100,main,NNN2NNNN,,44313.0,,0,Neg. Rate - Read:  - Raw: NNN2NNNN - Pre: 44313 ,-1.0,-1.0,-1.0,2.9,-1.0,-1.0,-1.0,-1.0
    1970-01-01T01:00:34+0100,main,N44433NN,,44313.0,,0,Rate too high - Read: 4443313 - Pre: 44313 - Rate: 4399000,-1.0,4.4,4.4,4.2,3.6,3.8,-1.0,-1.0
    cut off,main
    """

    @Test func theCsvGivesEveryReadingOfTheNumberWithTheDeviceTimeAndTheRawValue() {
        let readings = AIOnTheEdgeSource.parse(csv: Self.csv)
        #expect(readings.map(\.raw) == ["44313.319", "44313.519", "NNN2NNNN", "N44433NN"])
        #expect(readings[0].timestamp == Date(timeIntervalSince1970: 1_796_744_656)) // 2026-12-08T15:44:16Z
        #expect(readings[3].timestamp == Date(timeIntervalSince1970: 34))
        #expect(AIOnTheEdgeSource.parse(csv: Self.csv, numberName: "other").map(\.raw) == ["12.5"])
        #expect(AIOnTheEdgeSource.parse(csv: Self.csv, numberName: "none").isEmpty)
    }

    @Test func aLineCutOffInsideTheRawValueIsLeftOut() {
        let csv = "2026-12-10T01:51:57+0100,main,44315.656,,44315.657,,0.000,no error,4.0\n2026-12-10T01:56:57+0100,main,44315.6"
        #expect(AIOnTheEdgeSource.parse(csv: csv).map(\.raw) == ["44315.656"])
        #expect(AIOnTheEdgeSource.parse(csv: "2026-12-10T01:56:57+0100,main,44315.6,").map(\.raw) == ["44315.6"])
    }

    @Test(arguments: [("2026-12-09T18:31:57+0100", 1_796_837_517.0), ("2026-12-09T18:31:57+01:00", 1_796_837_517.0),
                      ("2026-12-09T17:31:57Z", 1_796_837_517.0), ("2026-12-09T17:31:57-0500", 1_796_855_517.0),
                      ("2024-02-29T00:00:00Z", 1_709_164_800.0)])
    func theDeviceTimestampIsParsedWithItsOffset(_ text: String, _ seconds: Double) {
        #expect(AIOnTheEdgeSource.date(of: Substring(text)) == Date(timeIntervalSince1970: seconds))
    }

    @Test(arguments: ["", "nope", "2026-13-09T18:31:57+0100", "2026-12-09T18:31:57+01", "2026-12-09 18:31:57"])
    func anUnreadableTimestampIsNil(_ text: String) {
        #expect(AIOnTheEdgeSource.date(of: Substring(text)) == nil)
    }

    @Test func yesterdaysLogFileIsNamedByTheCalendarOfTheTimeZone() {
        // Follow-up: unwrap with `try #require(...)` -- a lint fix must not change the trap-on-nil behavior of this fixture.
        // swiftlint:disable:next force_unwrapping
        let berlin = TimeZone(identifier: "Europe/Berlin")!
        #expect(AIOnTheEdgeSource.yesterday(from: date("2026-12-10T00:00:30+0100"), in: berlin) == "2026-12-09")
        #expect(AIOnTheEdgeSource.yesterday(from: date("2026-12-09T23:59:30+0000"), in: berlin) == "2026-12-09")
        #expect(AIOnTheEdgeSource.yesterday(from: date("2026-03-01T12:00:00+0100"), in: berlin) == "2026-02-28")
    }

    @Test(arguments: ["N44433NN", "", "-1.0", "1e3", "44313.3.2", "."])
    func aValueThatIsNotPurelyNumericIsNotNumeric(_ value: String) {
        #expect(!MeterReadingJob.isNumeric(value))
    }

    // MARK: rules

    @Test func theDevicesOwnVerdictIsIgnored() async throws {
        // The first line of the real log: the device marks it `Neg. Rate`, its raw value is a fine reading.
        let readings = AIOnTheEdgeSource.parse(csv: "2026-12-09T18:31:57+0100,main,44315.056,,44315.657,,0.000,Neg. Rate - Read:  - Raw: 44315.056 - Pre: 44315.657 ,4.0,4.0\n"
                                               + "2026-12-09T18:36:57+0100,main,44315.056,,44315.657,,0.000,Neg. Rate,4.0,4.0")
        #expect(readings.count == 2)
        let store = Store()
        let end = date("2026-12-09T18:36:57+0100")
        let job = MeterReadingJob(name: "gas",
                                  displayName: "Gaszähler",
                                  key: { Self.key },
                                  source: ListSource(readings: readings),
                                  cadence: .minutes(10),
                                  maxRatePerHour: 6,
                                  alertAfter: .hours(6),
                                  current: { _ in nil },
                                  report: { await store.add($0, $1, $2); return true },
                                  logger: Logger(label: "test"))
        #expect(try await job.run(Self.context(now: end)) == .succeeded)
        #expect(await store.reports.map(\.1) == [.number(44315.056)])
        #expect(await store.reports.first?.2 == .job("gas"))
    }

    @Test func aValueNeedsTwoOccurrencesInTheWindow() async throws {
        let (once, onceStore) = Self.job(["44313.429", "44313.500"], stored: 44313.429)
        // 44313.429 is twice... no: once each
        #expect(try await once.run(Self.context()) == .failed(reason: "No reading confirmed (2 equal or 5 rising) in the last 180 min: 2 readings, 2 numeric, 0 unread, 0 out of range"))
        #expect(await onceStore.reports.isEmpty)
        let (twice, twiceStore) = Self.job(["44313.500", "44313.500"], stored: 44313.429)
        #expect(try await twice.run(Self.context()) == .succeeded)
        #expect(await twiceStore.reports.map(\.1) == [.number(44313.5)])
    }

    @Test func theSmallestConfirmedCandidateWinsEvenWhenAWrongOneIsTheMajority() async throws {
        let (job, store) = Self.job(["44315.656", "44315.056", "44315.656", "44315.N56", "44315.656", "44315.056"], stored: 44314.985)
        #expect(try await job.run(Self.context()) == .succeeded)
        #expect(await store.reports.map(\.1) == [.number(44315.056)])
    }

    @Test func valuesBelowTheStoredOneAreNoCandidates() async throws {
        let (job, store) = Self.job(["44313.000", "44313.000", "44313.429", "44313.429"], stored: 44313.429)
        #expect(try await job.run(Self.context()) == .succeeded)
        #expect(await store.reports.map(\.1) == [.number(44313.429)])
    }

    @Test func valuesAboveTheRateBoundAreNoCandidates() async throws {
        // stored 10 min ago: at most 1 m³ more at 6 m³/h
        let (job, store) = Self.job(["44314.500", "44314.500", "44313.429", "44313.429"], stored: 44313.429, storedAt: Self.now.addingTimeInterval(-600))
        #expect(try await job.run(Self.context()) == .succeeded)
        #expect(await store.reports.map(\.1) == [.number(44313.429)])
        let (tooFar, tooFarStore) = Self.job(["44314.500", "44314.500"], stored: 44313.429, storedAt: Self.now.addingTimeInterval(-600))
        guard case .failed(let reason) = try await tooFar.run(Self.context()) else { Issue.record("not failed"); return }
        #expect(reason.hasSuffix("2 out of range"), Comment(rawValue: reason))
        #expect(await tooFarStore.reports.isEmpty)
        // the same value is fine once enough time has passed
        let (later, laterStore) = Self.job(["44314.500", "44314.500"], stored: 44313.429, storedAt: Self.now.addingTimeInterval(-3600))
        #expect(try await later.run(Self.context()) == .succeeded)
        #expect(await laterStore.reports.count == 1)
    }

    @Test func withoutAStoredValueTheFirstRunTakesTheSmallestConfirmedValue() async throws {
        let (job, store) = Self.job(["99999.9", "99999.9", "12.5", "12.5", "7.0"], stored: nil)
        #expect(try await job.run(Self.context()) == .succeeded)
        #expect(await store.reports.map(\.1) == [.number(12.5)])
    }

    @Test func aValueEqualToTheStoredOneIsOkAndReportedAgain() async throws {
        let (job, store) = Self.job(["44313.429", "44313.429", "44313.N29"], stored: 44313.429)
        #expect(try await job.run(Self.context()) == .succeeded)
        #expect(await store.reports.map(\.1) == [.number(44313.429)])
    }

    @Test func onlyReadingsOfTheWindowCount() async throws {
        // 30 min window: the two old 44313.500 are older than that
        let (job, store) = Self.job(["44313.500", "44313.500", "44313.429", "44313.600", "44313.429", "44313.600", "44313.600", "44313.429", "44313.429"], stored: 44313.429)
        // newest nine readings span 40 min; the oldest two are 35 and 40 min old
        #expect(try await job.run(Self.context()) == .succeeded)
        #expect(await store.reports.map(\.1) == [.number(44313.429)])
    }

    @Test func readingsWithADateOutsideTheLastDayAreIgnored() async throws {
        let bad = [MeterReading(timestamp: Date(timeIntervalSince1970: 34), raw: "44313.500"), MeterReading(timestamp: Date(timeIntervalSince1970: 34), raw: "44313.500"),
                   MeterReading(timestamp: Self.now.addingTimeInterval(3600), raw: "44313.500"), MeterReading(timestamp: Self.now.addingTimeInterval(3600), raw: "44313.500")]
        let store = Store()
        let job = MeterReadingJob(name: "gas",
                                  displayName: "Gaszähler",
                                  key: { Self.key },
                                  source: ListSource(readings: bad),
                                  cadence: .minutes(10),
                                  maxRatePerHour: 6,
                                  alertAfter: .hours(6),
                                  current: { _ in nil },
                                  report: { await store.add($0, $1, $2); return true },
                                  logger: Logger(label: "test"))
        guard case .failed = try await job.run(Self.context()) else { Issue.record("not failed"); return }
        #expect(await store.reports.isEmpty)
    }

    @Test func aRunWithNothingConfirmedFailsFirstAndIsDegradedAfterTheAlertTime() async throws {
        let values = ["44313.N29", "4N313.429", "N", "44313.429"]
        // a fresh job per run: every run adds a sample to the window of its job
        let startedAt = Self.now.addingTimeInterval(-3 * 3600)
        let (job, store) = Self.job(values, stored: 44313.429)
        // the unread readings and one lonely value: fails, 3 h after the start
        let failed = try await job.run(Self.context(lastSuccessAt: nil, failures: 5, startedAt: startedAt))
        #expect(failed == .failed(reason: "No reading confirmed (2 equal or 5 rising) in the last 180 min: 4 readings, 1 numeric, 3 unread, 0 out of range"))
        // 6 h and a minute after the last ok run: degraded
        let degraded = try await Self.job(values, stored: 44313.429).0.run(Self.context(lastSuccessAt: Self.now.addingTimeInterval(-6 * 3600 - 60), failures: 40))
        guard case .degraded(let reason) = degraded else { Issue.record("\(degraded)"); return }
        #expect(reason.hasPrefix("No reading confirmed (2 equal or 5 rising)"), Comment(rawValue: reason))
        // exactly 6 h is not yet more than the alert time
        #expect(try await Self.job(values, stored: 44313.429).0.run(Self.context(lastSuccessAt: Self.now.addingTimeInterval(-6 * 3600))) != .degraded(reason: ""))
        #expect(await store.reports.isEmpty)
    }

    // MARK: log and fallback

    /// Scripted answers: per run the log (or `nil`: it fails) and the current raw value (or `nil`: it fails).
    private actor Script: MeterSource {
        struct Offline: Error {}
        var runs: [(log: [MeterReading]?, raw: String?)]
        private(set) var sinces: [Date] = []
        init(_ runs: [(log: [MeterReading]?, raw: String?)]) { self.runs = runs }
        func log(since: Date, now: Date) async throws -> [MeterReading] {
            sinces.append(since)
            guard let log = runs[0].log else { throw Offline() }
            runs.removeFirst()
            return log
        }
        func currentRaw() async throws -> String {
            let run = runs.removeFirst()
            guard let raw = run.raw else { throw Offline() }
            return raw
        }
    }

    private func scripted(_ runs: [(log: [MeterReading]?, raw: String?)], store: Store = Store(), logger: Logger = Logger(label: "test")) -> (MeterReadingJob, Script, Store) {
        let script = Script(runs)
        let job = MeterReadingJob(name: "gas",
                                  displayName: "Gaszähler",
                                  key: { Self.key },
                                  source: script,
                                  cadence: .minutes(10),
                                  maxRatePerHour: 6,
                                  alertAfter: .hours(6),
                                  current: { _ in nil },
                                  report: { await store.add($0, $1, $2); return true },
                                  logger: logger)
        return (job, script, store)
    }

    private func at(_ minutes: Double) -> Date { Self.now.addingTimeInterval(minutes * 60) }

    @Test func theJobAsksForTheLogSinceTheStartOfItsWindow() async throws {
        let (job, script, _) = scripted([(Self.readings(["1.0"]), nil)])
        _ = try await job.run(Self.context())
        #expect(await script.sinces == [Self.now.addingTimeInterval(-3 * 3600)]) // the window of three hours is longer than the re-base span
    }

    @Test func yesterdaysFileIsFetchedOnlyWhenTheSpanReachesBeforeMidnight() {
        // Follow-up: unwrap with `try #require(...)` -- a lint fix must not change the trap-on-nil behavior of this fixture.
        // swiftlint:disable:next force_unwrapping
        let berlin = TimeZone(identifier: "Europe/Berlin")!
        let now = date("2026-12-10T02:00:00+0100")
        #expect(AIOnTheEdgeSource.needsYesterday(since: date("2026-12-09T23:00:00+0100"), now: now, in: berlin))
        #expect(!AIOnTheEdgeSource.needsYesterday(since: date("2026-12-10T00:00:00+0100"), now: now, in: berlin))
        #expect(!AIOnTheEdgeSource.needsYesterday(since: date("2026-12-10T01:00:00+0100"), now: now, in: berlin))
    }

    @Test func theLogIsTheWindowWhateverTheCadence() async throws {
        // the same device round twice in the log are two rows only because the device logged it twice: one run, two rows
        let store = Store()
        let (job, _, _) = scripted([(Self.readings(["44313.500", "44313.500"]), nil)], store: store)
        #expect(try await job.run(Self.context()) == .succeeded)
        #expect(await store.reports.map(\.1) == [.number(44313.5)])
    }

    @Test func whenTheLogFailsTheCurrentValueJoinsTheLastGoodLog() async throws {
        let store = Store()
        // run 1: the log holds .500 once; run 2: the log fails, the current value is .500 again: the log has the value, the
        // fallback sample counts with it
        let (job, _, _) = scripted([(Self.readings(["44313.500"]), nil), (nil, "44313.500")], store: store)
        guard case .failed = try await job.run(Self.context()) else { Issue.record("one row is not confirmed"); return }
        #expect(try await job.run(Self.context(now: at(10))) == .succeeded)
        #expect(await store.reports.map(\.1) == [.number(44313.5)])
    }

    @Test func fallbackSamplesAloneNeverConfirmAValue() async throws {
        let store = Store()
        let (job, _, _) = scripted([(nil, "44313.500"), (nil, "44313.500"), (nil, "44313.500")], store: store)
        for minutes in [0.0, 10, 20] {
            guard case .failed = try await job.run(Self.context(now: at(minutes))) else { Issue.record("confirmed by fallback alone"); return }
        }
        #expect(await store.reports.isEmpty)
    }

    @Test func aRecoveredLogReplacesTheFallbackSamples() async throws {
        let store = Store()
        // run 2 confirms with log + fallback; run 3 has a log with one row only: the fallback sample is gone
        let (job, _, _) = scripted([(Self.readings(["44313.500"]), nil), (nil, "44313.500"), (Self.readings(["44313.700"], endingAt: at(20)), nil)], store: store)
        _ = try await job.run(Self.context())
        #expect(try await job.run(Self.context(now: at(10))) == .succeeded)
        guard case .failed = try await job.run(Self.context(now: at(20))) else { Issue.record("the old rows and samples should be gone"); return }
        #expect(await store.reports.count == 1)
    }

    @Test func whenLogAndCurrentValueBothFailTheRunFails() async throws {
        let (job, _, store) = scripted([(nil, nil)])
        guard case .failed(let reason) = try await job.run(Self.context()) else { Issue.record("not failed"); return }
        #expect(reason.hasPrefix("The meter device cannot be read"))
        #expect(await store.reports.isEmpty)
        let (late, _, _) = scripted([(nil, nil)])
        guard case .degraded = try await late.run(Self.context(lastSuccessAt: Self.now.addingTimeInterval(-7 * 3600))) else { Issue.record("not degraded"); return }
    }

    @Test func aDeviceThatCannotBeReadFailsAndLaterDegrades() async throws {
        struct Offline: Error {}
        struct Dead: MeterSource {
            func currentRaw() async throws -> String { throw Offline() }
            func log(since: Date, now: Date) async throws -> [MeterReading] { throw Offline() }
        }
        let job = MeterReadingJob(name: "gas",
                                  displayName: "Gaszähler",
                                  key: { Self.key },
                                  source: Dead(),
                                  cadence: .minutes(10),
                                  maxRatePerHour: 6,
                                  alertAfter: .hours(6),
                                  current: { _ in nil },
                                  report: { _, _, _ in true },
                                  logger: Logger(label: "test"))
        guard case .failed(let reason) = try await job.run(Self.context()) else { Issue.record("not failed"); return }
        #expect(reason.hasPrefix("The meter device cannot be read"))
        guard case .degraded = try await job.run(Self.context(lastSuccessAt: Self.now.addingTimeInterval(-7 * 3600))) else { Issue.record("not degraded"); return }
    }

    @Test func anUnknownHomeFailsAndNothingIsReported() async throws {
        let store = Store()
        let job = MeterReadingJob(name: "gas",
                                  displayName: "Gaszähler",
                                  key: { nil },
                                  source: ListSource(readings: Self.readings(["1.0", "1.0"])),
                                  cadence: .minutes(10),
                                  maxRatePerHour: 6,
                                  alertAfter: .hours(6),
                                  current: { _ in nil },
                                  report: { await store.add($0, $1, $2); return true },
                                  logger: Logger(label: "test"))
        guard case .failed(let reason) = try await job.run(Self.context()) else { Issue.record("not failed"); return }
        #expect(reason.contains("does not know the home"))
        #expect(await store.reports.isEmpty)
    }

    @Test func everyReadingBelowTheStoredValueForTwoHoursRebasesIt() async throws {
        let collector = LogCollector()
        let logger = Logger(label: "test") { _ in collector }
        // 2 h 10 min of readings, a lonely .106 and a confirmed .105; all below the stored 44315.687
        var values = Array(repeating: "44315.N05", count: 20) + ["44315.105", "44315.106", "44315.105", "44315.105", "44315.105", "44315.105"]
        values.insert("44315.105", at: 0)
        let (job, store) = Self.job(values, stored: 44315.687, logger: logger)
        #expect(try await job.run(Self.context()) == .succeeded)
        #expect(await store.reports.map(\.1) == [.number(44315.105)])
        let warning = collector.entries.first { $0.level == .warning }
        #expect(warning?.metadata["old"] == "44315.687")
        #expect(warning?.metadata["new"] == "44315.105")
    }

    @Test func noRebaseWithoutTwoHoursOfLogOrWithOneReadingAtOrAboveTheStoredValue() async throws {
        let short = Array(repeating: "44315.105", count: 20) // 95 min
        let (shortJob, shortStore) = Self.job(short, stored: 44315.687)
        guard case .failed = try await shortJob.run(Self.context()) else { Issue.record("not failed"); return }
        #expect(await shortStore.reports.isEmpty)

        let long = Array(repeating: "44315.105", count: 30) + ["44315.687", "44315.105"]
        let (above, aboveStore) = Self.job(long, stored: 44315.687)
        // the 44315.687 of the last 30 min is no candidate alone; and it blocks the rebase
        #expect(try await above.run(Self.context()) != .succeeded)
        #expect(await aboveStore.reports.isEmpty)
    }

    // MARK: replay of the real log

    private func makeReplay(window: Duration = .hours(3), stored: Double = 44313.429, daysBack: Int = 1, startedAt: String = "2026-12-08T23:56:58+0100") throws -> Replay {
        let readings = try fixture("gas-08") + fixture("gas-09") + fixture("gas-10")
        return Replay(readings: readings, startedAt: date(startedAt), stored: stored, window: window, daysBack: daysBack, key: Self.key)
    }

    private static let misreads = [44315.656, 44315.657, 44315.687, 47314.767]

    @Test func theRealLogNeverStoresAMisreadValueWithAThreeHourWindow() async throws {
        let replay = try makeReplay(window: .hours(3), startedAt: "2026-12-09T00:00:00+0100")
        try await replay.run(from: date("2026-12-09T00:10:00+0100"), to: date("2026-12-10T14:00:00+0100"))
        let series = replay.store.series
        for bad in Self.misreads {
            #expect(!series.contains(bad), "stored \(bad)")
        }
        #expect(series == series.sorted())
        // 9 Dec evening: the true value after the long standstill at 44314.985
        let evening = try makeReplay(window: .hours(3), startedAt: "2026-12-09T00:00:00+0100")
        try await evening.run(from: date("2026-12-09T00:10:00+0100"), to: date("2026-12-09T23:50:00+0100"))
        #expect(evening.store.stored == 44315.056)
        // 10 Dec: 44315.105 and .107 on the way to 44315.369
        #expect(series.suffix(3) == [44315.105, 44315.107, 44315.369])
        #expect(replay.degradedCount() == 0)
    }

    @Test func theRealLogNeverStoresAMisreadValueWithASixHourWindowButLags() async throws {
        let replay = try makeReplay(window: .hours(6), startedAt: "2026-12-09T00:00:00+0100")
        try await replay.run(from: date("2026-12-09T00:10:00+0100"), to: date("2026-12-10T14:00:00+0100"))
        let series = replay.store.series
        for bad in Self.misreads {
            #expect(!series.contains(bad), "stored \(bad)")
        }
        #expect(series == series.sorted())
        #expect(series.contains(44315.056))
        // the true value was 44315.369 since 11:26, the window holds the stored value back
        #expect(replay.store.stored.map { $0 >= 44315.105 && $0 <= 44315.369 } == true)
        #expect(replay.degradedCount() == 0)
    }

    @Test func aRunningMeterIsFollowedAlthoughNoValueRepeats() async throws {
        let replay = Replay(readings: try fixture("gas-11"), startedAt: date("2026-12-11T14:00:00+0100"), stored: 44319.489, key: Self.key)
        try await replay.run(from: date("2026-12-11T14:06:00+0100"), to: date("2026-12-11T16:56:00+0100"))
        // the camera read 44323.985 at 16:49, the confirmation lags four readings behind
        #expect(replay.store.stored.map { $0 >= 44323.5 && $0 <= 44323.985 } == true)
        #expect(replay.store.series == replay.store.series.sorted())
        // misreads of single dials, all within the rate bound or far above it
        #expect(replay.store.series.allSatisfy { $0 < 44324 })
    }

    @Test func fourRisingReadingsDoNotConfirmAValue() async throws {
        let (job, store) = Self.job(["10.1", "10.2", "10.3", "10.4"], stored: 10.0)
        #expect(try await job.run(Self.context()) != .succeeded)
        #expect(await store.reports.isEmpty)
    }

    @Test func fiveRisingReadingsConfirmTheFirstOfThemAndSkipMisreads() async throws {
        let (job, store) = Self.job(["10.1", "10.2", "17.9", "10.3", "10.4", "10.5"], stored: 10.0)
        #expect(try await job.run(Self.context()) == .succeeded)
        #expect(await store.reports.map(\.1) == [.number(10.1)])
    }

    @Test func aMisreadStoredValueIsRebasedAfterTwoHoursOfLowerReadings() async throws {
        let replay = try makeReplay(window: .minutes(180), stored: 44315.687, daysBack: 0, startedAt: "2026-12-10T00:00:00+0100")
        let start = date("2026-12-10T00:00:00+0100")
        try await replay.run(from: start, to: date("2026-12-10T14:00:00+0100"))
        let series = replay.store.series
        // the first value is the misread; the next one needs the 2 h of lower readings, it is below the misread
        #expect(series.first == 44315.687)
        #expect(series[1] < 44315.687)
        let rebase = try #require(replay.outcomes.first { replay.store.firstReport(of: series[1]) == $0.0 })
        #expect(rebase.0.timeIntervalSince(start) >= 2 * 3600 - 600)
        #expect(rebase.0.timeIntervalSince(start) <= 3 * 3600)
        #expect(replay.store.stored.map { $0 >= 44315.105 && $0 <= 44315.369 } == true)
        #expect(replay.degradedCount() == 0)
    }

    @Test func aWeekOfStandstillIsOkEveryRunAndStoresNothingNew() async throws {
        let start = date("2026-06-01T00:00:00+0200")
        let readings = (0..<(7 * 288)).map { MeterReading(timestamp: start.addingTimeInterval(Double($0) * 300), raw: "44313.429") }
        let replay = Replay(readings: readings, startedAt: start, stored: 44313.429, key: Self.key)
        try await replay.run(from: start.addingTimeInterval(3600), to: start.addingTimeInterval(7 * 86_400 - 600))
        // the first run after the start has one sample only and fails, from the second on every run is ok
        #expect(replay.outcomes.dropFirst().allSatisfy { $0.1 == .succeeded })
        #expect(replay.store.series == [44313.429])
        #expect(replay.outcomes.count > 900)
    }

    @Test func aDeadDeviceAndAWindowOfUnreadValuesTurnDegradedAfterSixHours() async throws {
        let start = date("2026-12-10T00:00:00+0100")
        let unread = (0..<200).map { MeterReading(timestamp: start.addingTimeInterval(Double($0) * 300), raw: "44315.N56") }
        let replay = Replay(readings: unread, startedAt: start, stored: 44315.369, key: Self.key)
        try await replay.run(from: start.addingTimeInterval(600), to: start.addingTimeInterval(12 * 3600))
        let firstDegraded = try #require(replay.outcomes.first { if case .degraded = $0.1 { true } else { false } })
        #expect(firstDegraded.0.timeIntervalSince(start) > 6 * 3600)
        #expect(firstDegraded.0.timeIntervalSince(start) <= 6 * 3600 + 600)
        #expect(replay.outcomes.prefix { $0.0 < firstDegraded.0 }.allSatisfy { if case .failed = $0.1 { true } else { false } })
        #expect(replay.store.series == [44315.369])

        // a device that does not answer at all
        let dead = Replay(readings: [], startedAt: start, stored: 44315.369, key: Self.key)
        var now = start
        for _ in 0..<50 {
            now = now.addingTimeInterval(600)
            try await dead.run(at: now, deviceFailing: true)
        }
        #expect(dead.degradedCount() > 0)
        #expect(dead.store.series == [44315.369])
    }
}

/// A device whose log is `readings`; the latest of them is its current round.
private struct ListSource: MeterSource {
    struct Offline: Error {}
    let readings: [MeterReading]
    var logWorks = true
    func log(since: Date, now: Date) async throws -> [MeterReading] {
        guard logWorks else { throw Offline() }
        return readings
    }
    func currentRaw() async throws -> String {
        guard let latest = readings.max(by: { $0.timestamp < $1.timestamp }) else { throw Offline() }
        return latest.raw
    }
}

@Suite("MeterReadingJob error summary")
struct MeterReadingJobErrorSummaryTests {
    @Test("a refused connection names host, path and cause in one line")
    func refused() {
        let url = URL(string: "http://192.168.5.7/data")!
        let error = URLError(.cannotConnectToHost, userInfo: [NSURLErrorFailingURLErrorKey: url])
        #expect(MeterReadingJob.summary(of: error) == "192.168.5.7/data: connection refused")
    }

    @Test("a timeout without URL gives only the cause")
    func timeout() {
        #expect(MeterReadingJob.summary(of: URLError(.timedOut)) == "timed out")
    }
}
