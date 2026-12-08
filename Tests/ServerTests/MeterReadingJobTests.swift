//
//  MeterReadingJobTests.swift
//  HomeAutomation
//

import Foundation
@testable import HAModels
@testable import ServerKit
import Logging
import Testing

private actor Store {
    var last: MeterReadingJob.LastReading?
    var reports: [(PropertyKey, Value, Origin)] = []
    func set(_ last: MeterReadingJob.LastReading?) { self.last = last }
    func add(_ key: PropertyKey, _ value: Value, _ origin: Origin) { reports.append((key, value, origin)) }
}

private struct FixedSource: MeterSource {
    let sample: MeterSample
    func read() async throws -> MeterSample { sample }
}

struct MeterReadingJobTests {
    private static let key = PropertyKey(home: HomeID(UUID()), type: .gasMeterReading)
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private static func job(_ sample: MeterSample, store: Store, maxRate: Double = 5) -> MeterReadingJob {
        MeterReadingJob(name: "gas", key: { key }, source: FixedSource(sample: sample), maxRatePerHour: maxRate,
                        cadence: .minutes(10), failureAlertThreshold: 3,
                        lastReading: { _ in await store.last },
                        report: { await store.add($0, $1, $2); return true },
                        now: { now },
                        logger: Logger(label: "test"))
    }

    // MARK: parsing

    private static let csv = """
    2026-12-08T16:44:16+0100,main,44313.319,44313.321,44313.321,-0.000000,0.000,no error,4.0,4.1,3.0,1.0,3.0,3.5,1.2,9.6
    2026-12-08T16:49:16+0100,main,44313.519,,44313.321,,0.000,Rate too high - Read: 44313.519 - Pre: 44313.321 - Rate: 0.198,4.0,4.1,3.0,1.0,3.0,5.5,1.6,9.6
    2026-12-08T15:30:31+0100,main,NNN2NNNN,,44313.0,,0,Neg. Rate - Read:  - Raw: NNN2NNNN - Pre: 44313 ,-1.0,-1.0,-1.0,2.9,-1.0,-1.0,-1.0,-1.0
    1970-01-01T01:00:34+0100,main,N44433NN,,44313.0,,0,Rate too high - Read: 4443313 - Pre: 44313 - Rate: 4399000,-1.0,4.4,4.4,4.2,3.6,3.8,-1.0,-1.0
    """

    private static func line(_ index: Int) -> String { csv.split(separator: "\n")[index].trimmingCharacters(in: .whitespaces) }

    @Test func csvLineWithoutErrorGivesTheValue() throws {
        let sample = try AIOnTheEdgeSource.parse(csv: Self.line(0))
        #expect(sample == MeterSample(value: "44313.321", errorText: "no error"))
    }

    @Test func csvLineWithErrorFallsBackToTheRawValue() throws {
        let rate = try AIOnTheEdgeSource.parse(csv: Self.line(1))
        #expect(rate.value == "44313.519")
        #expect(rate.errorText?.hasPrefix("Rate too high") == true)
        let unread = try AIOnTheEdgeSource.parse(csv: Self.line(2))
        #expect(unread.value == "NNN2NNNN")
        #expect(unread.errorText?.hasPrefix("Neg. Rate") == true)
        let reboot = try AIOnTheEdgeSource.parse(csv: Self.line(3))
        #expect(reboot.value == "N44433NN")
    }

    @Test func csvTakesTheNewestLineOfTheNumber() throws {
        let sample = try AIOnTheEdgeSource.parse(csv: Self.csv)
        #expect(sample.value == "N44433NN")
        #expect(throws: AIOnTheEdgeSource.ParseError.self) { try AIOnTheEdgeSource.parse(csv: Self.csv, numberName: "other") }
    }

    @Test func jsonOfTheDevice() throws {
        let ok = Data(#"{"main":{"value":"44313.321","raw":"44313.319","pre":"44313.321","error":"no error","rate":"0.0","timestamp":"2026-12-08T16:44:16+0100"}}"#.utf8)
        #expect(try AIOnTheEdgeSource.parse(json: ok) == MeterSample(value: "44313.321", errorText: "no error"))
        let failed = Data(#"{"main":{"value":"","raw":"44313.529","pre":"44313.321","error":"Rate too high - Read: 44313.529 - Pre: 44313.321 - Rate: 0.208","rate":"","timestamp":"2026-12-08T16:44:16+0100"}}"#.utf8)
        let sample = try AIOnTheEdgeSource.parse(json: failed)
        #expect(sample.value == "44313.529")
        #expect(sample.errorText?.hasPrefix("Rate too high") == true)
        #expect(throws: AIOnTheEdgeSource.ParseError.self) { try AIOnTheEdgeSource.parse(json: Data("nope".utf8)) }
    }

    // MARK: plausibility

    @Test func reportsAPlausibleReadingWithTheJobOrigin() async throws {
        let store = Store()
        await store.set((44313.0, Self.now.addingTimeInterval(-600)))
        try await Self.job(MeterSample(value: "44313.321", errorText: "no error"), store: store).run(plannedAt: Self.now)
        let reports = await store.reports
        #expect(reports.count == 1)
        #expect(reports[0].0 == Self.key)
        #expect(reports[0].1 == .number(44313.321))
        #expect(reports[0].2 == .job("gas"))
    }

    @Test func theFirstReadingNeedsNoPredecessor() async throws {
        let store = Store()
        try await Self.job(MeterSample(value: "44313.321", errorText: "no error"), store: store).run(plannedAt: Self.now)
        #expect(await store.reports.count == 1)
    }

    @Test func aDecreasingValueFails() async {
        let store = Store()
        await store.set((44313.321, Self.now.addingTimeInterval(-600)))
        await #expect(throws: MeterReadingJob.Failure.decreased(value: 44313.0, last: 44313.321)) {
            try await Self.job(MeterSample(value: "44313.0", errorText: "no error"), store: store).run(plannedAt: Self.now)
        }
        #expect(await store.reports.isEmpty)
    }

    @Test func aTooHighRateFails() async {
        let store = Store()
        await store.set((44313.0, Self.now.addingTimeInterval(-600))) // 10 minutes
        // 1 m³ in 10 minutes = 6 m³/h > 5
        await #expect(throws: MeterReadingJob.Failure.rateTooHigh(ratePerHour: 6, maxRatePerHour: 5)) {
            try await Self.job(MeterSample(value: "44314.0", errorText: "no error"), store: store).run(plannedAt: Self.now)
        }
        #expect(await store.reports.isEmpty)
    }

    @Test func aRateAtTheLimitPasses() async throws {
        let store = Store()
        await store.set((44313.0, Self.now.addingTimeInterval(-3600)))
        try await Self.job(MeterSample(value: "44318.0", errorText: "no error"), store: store).run(plannedAt: Self.now)
        #expect(await store.reports.count == 1)
    }

    @Test(arguments: ["N44433NN", "", "-1.0", "1e3", "44313.3.2", "."])
    func aValueThatIsNotPurelyNumericFails(_ value: String) async {
        let store = Store()
        await #expect(throws: MeterReadingJob.Failure.notNumeric(value)) {
            try await Self.job(MeterSample(value: value, errorText: "no error"), store: store).run(plannedAt: Self.now)
        }
        #expect(await store.reports.isEmpty)
    }

    @Test func aDeviceErrorFailsEvenWithANumericRawValue() async {
        let store = Store()
        let text = "Rate too high - Read: 44313.519 - Pre: 44313.321 - Rate: 0.198"
        await #expect(throws: MeterReadingJob.Failure.deviceError(text)) {
            try await Self.job(MeterSample(value: "44313.519", errorText: text), store: store).run(plannedAt: Self.now)
        }
        #expect(await store.reports.isEmpty)
    }
}
