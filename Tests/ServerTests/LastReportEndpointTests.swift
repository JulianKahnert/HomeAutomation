//
//  LastReportEndpointTests.swift
//  HomeAutomationServer
//

import Fluent
import Foundation
import HAApplicationLayer
@testable import HAImplementations
@testable import HAModels
@testable import ServerKit
import SQLKit
@testable import StarActorSystem
import XCTVapor

/// `/health` carries the last report per source (memory of the home manager); the history route the stored last report of the entity.
final class LastReportEndpointTests: XCTestCase {
    var app: Application!
    private let token = "last-report-test-token"
    private var homeManager: HomeManager!
    private let switchId = testKey(placeId: "Bad - OG", name: "Licht", characteristic: .switcher)
    private let changedAt = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        app = try await Application.make(.testing)
        app.environment.arguments = ["serve"]
        app.authToken = token
        app.authDisabled = false
        app.homeAutomationConfigService = HomeAutomationConfigService(persist: { _ in })
        app.automationService = try await makeAutomationService(automations: [])
        app.starActorSystem = StarActorSystem(name: "last-report-tests")
        let entityKey = UUID()
        let entityRow: [String: any Sendable] = ["id": entityKey, "characteristicType": switchId.type.rawValue,
                                                 "functionId": UUID?.some(switchId.owner.rawID), "roomId": UUID?.none, "homeId": UUID?.none,
                                                 "lastReport": Date?.none]
        let changeRow: [String: any Sendable] = ["id": 1, "entityId": entityKey, "timestamp": changedAt,
                                                 "number": Double?.some(1), "text": String?.none, "origin": Origin.homekit.rawValue]
        app.databases.use(InMemoryDatabaseConfiguration(rows: [EntityDbItem.schema: [entityRow],
                                                               EntityChangeDbItem.schema: [changeRow]]),
                          as: DatabaseID(string: "in-memory"),
                          isDefault: true)
        homeManager = await HomeManager(getAdapter: { nil },
                                        storageRepo: MemoryStorage(),
                                        notificationSender: SilentSender(),
                                        location: Location(latitude: 52.52, longitude: 13.405),
                                        directory: TestIDsDirectory())
        app.homeManager = homeManager
        try routes(app)
    }

    override func tearDown() async throws {
        try await app.asyncShutdown()
        app = nil
    }

    private func get(_ path: String) async throws -> (HTTPStatus, Data) {
        var status: HTTPStatus = .internalServerError
        var body = Data()
        try await app.test(.GET,
                           path,
                           beforeRequest: { req in
            req.headers.add(name: .authorization, value: "Bearer \(token)")
        }, afterResponse: { res async in
            status = res.status
            body = Data(res.body.readableBytesView)
        })
        return (status, body)
    }

    func testHealthListsTheLastReportPerSource() async throws {
        try await adapterIsUp()
        await homeManager.addEntityHistory(EntityStorageItem(key: switchId, timestamp: changedAt, isDeviceOn: true))
        let valve = testKey(placeId: "Bad - OG", name: "Thermo", characteristic: .valve)
        await homeManager.addEntityHistory(EntityStorageItem(key: valve, timestamp: changedAt, valveOpen: true, origin: .job("ValveJob")))
        let reports = await homeManager.lastReports()

        let (status, body) = try await get("/health")

        XCTAssertEqual(status, .ok, utf8Text(body))
        let health = try JSONDecoder().decode(Health.self, from: body)
        XCTAssertEqual(Set(health.lastReports.keys), ["homekit", "ValveJob"])
        XCTAssertEqual(health.lastReports["homekit"], reports["homekit"]?.formatted(.iso8601))
        XCTAssertEqual(health.lastReports["ValveJob"], reports["ValveJob"]?.formatted(.iso8601))
    }

    func testHealthListsNoSourceBeforeTheFirstReport() async throws {
        try await adapterIsUp()

        let (status, body) = try await get("/health")

        XCTAssertEqual(status, .ok, utf8Text(body))
        XCTAssertEqual(try JSONDecoder().decode(Health.self, from: body).lastReports, [:])
    }

    func testHealthReportsACompleteConfig() async throws {
        try await adapterIsUp()

        let (status, body) = try await get("/health")

        XCTAssertEqual(status, .ok, utf8Text(body))
        let health = try JSONDecoder().decode(Health.self, from: body)
        XCTAssertTrue(health.configComplete)
        XCTAssertEqual(health.skippedAutomations, 0)
    }

    func testHealthReportsAConfigWithAnUnreadableAutomation() async throws {
        try await adapterIsUp()
        var report = ConfigReadReport()
        report.skippedAutomations = [SkippedAutomation(type: "Broken", name: "Kaputt")]
        app.homeAutomationConfigService = HomeAutomationConfigService(readReport: report, persist: { _ in })

        let (status, body) = try await get("/health")

        XCTAssertEqual(status, .ok, utf8Text(body))
        let health = try JSONDecoder().decode(Health.self, from: body)
        XCTAssertFalse(health.configComplete)
        XCTAssertEqual(health.skippedAutomations, 1)
    }

    func testTheUnhealthyAnswerStillCarriesTheConfigState() async throws {
        // no adapter hello: the link is not up, so `/health` answers 503
        var report = ConfigReadReport()
        report.skippedAutomations = [SkippedAutomation(type: "Broken", name: "Kaputt")]
        app.homeAutomationConfigService = HomeAutomationConfigService(readReport: report, persist: { _ in })

        let (status, body) = try await get("/health")

        XCTAssertEqual(status, .serviceUnavailable, utf8Text(body))
        let health = try JSONDecoder().decode(UnhealthyAnswer.self, from: body)
        XCTAssertEqual(health.configComplete, false)
        XCTAssertEqual(health.skippedAutomations, 1)
        XCTAssertTrue(health.reason.contains("Adapter connection status"))
    }

    /// A scheduler with one job that has failed `failures` times in a row and degrades after two.
    private func schedulerWithFailingJob(failures: Int, kind: FailingJob.Kind = .serverDegraded) async -> Scheduler {
        let scheduler = Scheduler(jobs: [FailingJob(kind: kind)])
        for minute in 0..<failures {
            await scheduler.tick(plannedAt: Date(timeIntervalSince1970: 6000 + Double(minute) * 600))
            for _ in 0..<500 {
                if await scheduler.jobStatuses[0].consecutiveFailures == minute + 1 { break }
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        return scheduler
    }

    /// Like `configure`: the scheduler for `/status` and its two reasons for the health the home manager reports.
    private func install(_ scheduler: Scheduler) async {
        app.scheduler = scheduler
        await homeManager.setAlertReason { await scheduler.alertReason }
        await homeManager.setServerDegradedReason { await scheduler.serverDegradedReason }
    }

    func testAFailedJobLeavesTheServerHealthyAndRaisesNoAlert() async throws {
        try await adapterIsUp()
        await install(await schedulerWithFailingJob(failures: 3, kind: .failed))

        let (status, body) = try await get("/health")

        XCTAssertEqual(status, .ok, utf8Text(body))
        let alert = await homeManager.alertHealth()
        XCTAssertFalse(alert.isDegraded, "\(alert)")
    }

    func testADegradedJobRaisesTheAlertButHealthStays200() async throws {
        try await adapterIsUp()
        await install(await schedulerWithFailingJob(failures: 1, kind: .degraded))

        let (status, body) = try await get("/health")

        XCTAssertEqual(status, .ok, utf8Text(body))
        guard case .degraded(let reason) = await homeManager.alertHealth() else { return XCTFail("no alert") }
        XCTAssertEqual(reason, "Gaszähler: meter offline")
        let serverHealth = await homeManager.homeKitHealth()
        XCTAssertFalse(serverHealth.isDegraded)
    }

    func testAServerDegradedJobAnswers503WithItsNameAndLastError() async throws {
        try await adapterIsUp()
        await install(await schedulerWithFailingJob(failures: 1))

        let (status, body) = try await get("/health")

        XCTAssertEqual(status, .serviceUnavailable, utf8Text(body))
        let answer = try JSONDecoder().decode(UnhealthyAnswer.self, from: body)
        XCTAssertTrue(answer.reason.hasPrefix("Gaszähler: "), answer.reason)
        XCTAssertTrue(answer.reason.contains("meter offline"), answer.reason)
    }

    func testAnOkRunAfterAServerDegradedOneTurnsHealthBackTo200() async throws {
        try await adapterIsUp()
        let switchable = SwitchableJob()
        let scheduler = Scheduler(jobs: [switchable])
        await install(scheduler)

        func runOnce(_ minute: Int, expectingRuns count: Int) async {
            await scheduler.tick(plannedAt: Date(timeIntervalSince1970: 6000 + Double(minute) * 600))
            for _ in 0..<500 {
                if await switchable.runs == count, await scheduler.jobStatuses[0].lastRunAt != nil,
                   await !scheduler.isRunning("gas") { break }
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        await runOnce(0, expectingRuns: 1)
        let (down, body) = try await get("/health")
        XCTAssertEqual(down, .serviceUnavailable, utf8Text(body))
        XCTAssertTrue(try JSONDecoder().decode(UnhealthyAnswer.self, from: body).reason.hasPrefix("Gaszähler: "))

        await switchable.setFails(false)
        await runOnce(1, expectingRuns: 2)

        let (upStatus, upBody) = try await get("/health")
        XCTAssertEqual(upStatus, .ok, utf8Text(upBody))
    }

    func testTheHomeManagerReportsTheDegradedJobToTheHealthCheckAutomation() async throws {
        await install(await schedulerWithFailingJob(failures: 1, kind: .degraded))

        let health = await homeManager.alertHealth()

        guard case .degraded(let reason) = health else { return XCTFail("\(health)") }
        XCTAssertTrue(reason.hasPrefix("Gaszähler: "), reason)
    }

    func testStatusAnswersTheAdapterStateAndEveryJob() async throws {
        try await adapterIsUp()
        await install(await schedulerWithFailingJob(failures: 2, kind: .degraded))

        let (status, body) = try await get("/status")

        XCTAssertEqual(status, .ok, utf8Text(body))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let answer = try decoder.decode(ServerStatus.self, from: body)
        XCTAssertEqual(answer.adapter.state, "connected")
        XCTAssertEqual(answer.jobs.count, 1)
        XCTAssertEqual(answer.jobs[0].displayName, "Gaszähler")
        XCTAssertEqual(answer.jobs[0].state, .degraded)
        XCTAssertEqual(answer.jobs[0].consecutiveFailures, 2)
        XCTAssertEqual(answer.jobs[0].cadenceMinutes, 10)
        XCTAssertEqual(answer.jobs[0].lastError?.contains("meter offline"), true)
    }

    func testStatusNamesAnAdapterThatIsNotConnected() async throws {
        let (status, body) = try await get("/status")

        XCTAssertEqual(status, .ok, utf8Text(body))
        let answer = try JSONDecoder().decode(ServerStatus.self, from: body)
        XCTAssertEqual(answer.adapter.state, "connecting")
        XCTAssertEqual(answer.jobs, [])
    }

    private func queryHistory(of key: PropertyKey) async throws -> (HTTPStatus, Data) {
        var status: HTTPStatus = .internalServerError
        var body = Data()
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let json: [String: Any] = ["keys": [["level": key.owner.level.rawValue, "id": key.owner.rawID.uuidString, "characteristicType": key.type.rawValue]],
                                   "start": changedAt.addingTimeInterval(-7200).formatted(format), "end": changedAt.addingTimeInterval(7200).formatted(format)]
        try await app.test(.POST,
                           "/history/query",
                           beforeRequest: { req in
            req.headers.add(name: .authorization, value: "Bearer \(token)")
            req.headers.contentType = .json
            req.body = ByteBuffer(data: try JSONSerialization.data(withJSONObject: json))
        }, afterResponse: { res async in
            status = res.status
            body = Data(res.body.readableBytesView)
        })
        return (status, body)
    }

    func testHistoryCarriesTheStoredLastReportOfTheProperty() async throws {
        let lastReport = changedAt.addingTimeInterval(600)
        let older = EntityStorageItem(key: switchId, timestamp: changedAt.addingTimeInterval(-3600), isDeviceOn: false)
        let newest = EntityStorageItem(key: switchId, timestamp: changedAt, isDeviceOn: true, lastReport: lastReport)
        // no core: the answer comes from storage alone
        app.storageReader = MemoryStorage(seed: [older, newest])

        let (status, body) = try await queryHistory(of: switchId)

        XCTAssertEqual(status, .ok, utf8Text(body))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            return try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)
        }
        let result = try XCTUnwrap(decoder.decode(HistoryAnswer.self, from: body).results.first)
        XCTAssertEqual(result.entries.count, 2)
        XCTAssertEqual(try XCTUnwrap(result.lastReport).timeIntervalSince1970, lastReport.timeIntervalSince1970, accuracy: 1)
    }

    func testTheNewestChangeCountsAsTheLastReportBeforeAnyStoredReport() async throws {
        let (status, body) = try await queryHistory(of: switchId)

        XCTAssertEqual(status, .ok, utf8Text(body))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            return try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)
        }
        let result = try XCTUnwrap(decoder.decode(HistoryAnswer.self, from: body).results.first)
        XCTAssertFalse(result.entries.isEmpty)
        // no stored report time: the change's own timestamp counts as the report
        XCTAssertEqual(try XCTUnwrap(result.lastReport).timeIntervalSince1970, changedAt.timeIntervalSince1970, accuracy: 1)
    }

    private struct HistoryAnswer: Decodable {
        struct Result: Decodable {
            struct Entry: Decodable { let t: Date }
            let entries: [Entry]
            let lastReport: Date?
        }
        let results: [Result]
    }

    /// The adapter link reaches `.up` once the peer's hello arrived.
    private func adapterIsUp() async throws {
        let system = app.starActorSystem
        let connection = SilentConnection()
        await system.attach(connection)
        let hello = try JSONEncoder().encode(WireEnvelope.hello(Hello(protocolVersion: StarActorSystem.protocolVersion)))
        await system.receive(hello, from: connection)
        XCTAssertEqual(system.latestConnectionStatus, .up)
    }

    private struct Health: Decodable {
        let lastReports: [String: String]
        let configComplete: Bool
        let skippedAutomations: Int
    }

    private struct UnhealthyAnswer: Decodable {
        let reason: String
        let configComplete: Bool?
        let skippedAutomations: Int?
    }
}

/// A link to the adapter that swallows every frame.
private final class SilentConnection: WireConnection, @unchecked Sendable {
    func send(_ data: Data) async throws {}
    func close() async {}
}

private struct FailingJob: ScheduledJob {
    struct Failure: Error, CustomStringConvertible { var description: String { "meter offline" } }
    let name = "gas"
    let displayName = "Gaszähler"
    let cadence: Duration = .minutes(10)
    enum Kind { case failed, degraded, serverDegraded }
    let kind: Kind
    func run(_ context: JobRunContext) async throws -> JobOutcome {
        switch kind {
        case .failed: .failed(reason: "\(Failure())")
        case .degraded: .degraded(reason: "\(Failure())")
        case .serverDegraded: .serverDegraded(reason: "\(Failure())")
        }
    }
}

private actor SwitchableJob: ScheduledJob {
    nonisolated let name = "gas"
    nonisolated let displayName = "Gaszähler"
    nonisolated let cadence: Duration = .minutes(10)
    private(set) var runs = 0
    private var fails = true
    func setFails(_ value: Bool) { fails = value }
    func run(_ context: JobRunContext) async throws -> JobOutcome {
        runs += 1
        return fails ? .serverDegraded(reason: "\(FailingJob.Failure())") : .succeeded
    }
}

private extension HomeKitHealth {
    var isDegraded: Bool {
        if case .degraded = self { return true }
        return false
    }
}
