//
//  ServerOwnedEntityTests.swift
//  HomeAutomationServer
//

import Fluent
import Foundation
import HAApplicationLayer
@testable import HAImplementations
@testable import HAModels
@testable import ServerKit
import StarActorSystem
import Synchronization
import XCTVapor

final class ServerOwnedEntityTests: XCTestCase {
    var app: Application!
    private var loop: Task<Void, Never>!
    private let token = "server-owned-test-token"

    override func setUp() async throws {
        app = try await Application.make(.testing)
        app.environment.arguments = ["serve"]
        app.authToken = token
        app.authDisabled = false
        app.homeAutomationConfigService = HomeAutomationConfigService(persist: { _ in })
        app.automationService = try await makeAutomationService(automations: [])
        app.starActorSystem = StarActorSystem(name: "server-owned-tests")
        app.databases.use(InMemoryDatabaseConfiguration(), as: DatabaseID(string: "in-memory"), isDefault: true)
        // no adapter: a server-owned entity needs none, a HomeKit entity cannot be checked
        app.homeManager = await HomeManager(getAdapter: { nil },
                                            storageRepo: MemoryStorage(),
                                            notificationSender: SilentSender(),
                                            location: Location(latitude: 52.52, longitude: 13.405))
        loop = app.startEventLoop()
        try routes(app)
    }

    override func tearDown() async throws {
        loop.cancel()
        try await app.asyncShutdown()
        app = nil
    }

    func testAReportedChangeReachesAnAutomationOnceWithOriginServer() async throws {
        let holiday = PropertyKey.serverOwned(name: "holiday", characteristic: .switcher)
        let (stream, continuation) = AsyncStream.makeStream(of: HomeInput.self)
        // wired like configure.swift
        let homeManager = await HomeManager(getAdapter: { nil },
                                            storageRepo: MemoryStorage(),
                                            notificationSender: SilentSender(),
                                            location: Location(latitude: 52.52, longitude: 13.405),
                                            directory: TestIDsDirectory(),
                                            onReportedChange: { continuation.yield(.event(.change($0))) })
        let seen = Mutex<[Reading]>([])
        let automation = RecordingAutomation(key: holiday, onTrigger: { item in seen.withLock { $0.append(item) } })
        let automationService = try AutomationService(using: homeManager, runs: NoRuns(), automations: [automation])
        let loop = Task {
            await HomeEventProcessingJob(gauge: EventLoopGauge(),
                                         homeEventsStream: stream,
                                         automationService: automationService,
                                         homeManager: homeManager).run()
        }
        defer { loop.cancel() }

        try await homeManager.report(holiday, value: .bool(true))
        // unchanged: no event
        try await homeManager.report(holiday, value: .bool(true))
        try await homeManager.report(holiday, value: .bool(false))
        // a polling job reports with its own origin and is checked at the source just the same
        try await homeManager.report(holiday, value: .bool(true), origin: .job("EnergyPriceJob"))
        try await waitUntil { seen.withLock { $0.count } >= 3 }
        await automationService.waitUntilIdle()

        // Each change arrives once. A second check in the loop would find the state already set and drop the event.
        let items = seen.withLock { $0 }
        XCTAssertEqual(items.map(\.isDeviceOn), [true, false, true])
        XCTAssertEqual(items.map(\.origin), [.server, .server, .job("EnergyPriceJob")])
    }

    func testAReportedStateAppearsInTheHistoryRoute() async throws {
        let holiday = PropertyKey.serverOwned(name: "holiday", characteristic: .switcher)
        let homeManager = await HomeManager(getAdapter: { nil },
                                            storageRepo: app.entityStorageDbRepository,
                                            notificationSender: SilentSender(),
                                            location: Location(latitude: 52.52, longitude: 13.405),
                                            directory: TestIDsDirectory())
        app.homeManager = homeManager

        try await homeManager.report(holiday, value: .bool(true))

        // the background queue stores the report
        var body = Data()
        try await waitUntil {
            body = try await self.queryHistory(of: holiday)
            return try JSONDecoder().decode(History.self, from: body).results.first?.entries.isEmpty == false
        }
        let result = try XCTUnwrap(JSONDecoder().decode(History.self, from: body).results.first)
        XCTAssertEqual(result.entries.count, 1)
        XCTAssertEqual(result.valueKind, "switcher")
        XCTAssertEqual(result.entries.first?.flag, true)
    }

    private func queryHistory(of key: PropertyKey) async throws -> Data {
        var body = Data()
        let json: [String: Any] = ["keys": [["level": key.owner.level.rawValue, "id": key.owner.rawID.uuidString, "characteristicType": key.type.rawValue]],
                                   "start": Date().addingTimeInterval(-3600).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))]
        try await app.test(.POST,
                           "/history/query",
                           beforeRequest: { req in
            req.headers.add(name: .authorization, value: "Bearer \(token)")
            req.headers.contentType = .json
            req.body = ByteBuffer(data: try JSONSerialization.data(withJSONObject: json))
        }, afterResponse: { res async in
            XCTAssertEqual(res.status, .ok)
            body = Data(res.body.readableBytesView)
        })
        return body
    }

    private func get(_ path: String) async throws -> Data {
        var body = Data()
        try await app.test(.GET,
                           path,
                           beforeRequest: { req in
            req.headers.add(name: .authorization, value: "Bearer \(token)")
        }, afterResponse: { res async in
            XCTAssertEqual(res.status, .ok)
            body = Data(res.body.readableBytesView)
        })
        return body
    }

    private func waitUntil(timeout: Duration = .seconds(30), _ condition: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while try await !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("condition not met within \(timeout)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private struct HistoryEntry: Decodable {
        let flag: Bool?
        private enum CodingKeys: String, CodingKey { case flag = "b" }
    }

    private struct History: Decodable {
        struct Result: Decodable {
            let valueKind: String?
            let entries: [HistoryEntry]
        }
        let results: [Result]
    }
}

/// Triggers on every change of its entity and records it; sees every change, none collapsed.
private struct RecordingAutomation: Automatable {
    var isActive = true
    let name = "recording"
    let key: PropertyKey
    let onTrigger: @Sendable (Reading) -> Void
    var lanePolicy: LanePolicy { .runEach }

    init(key: PropertyKey, onTrigger: @escaping @Sendable (Reading) -> Void) {
        self.key = key
        self.onTrigger = onTrigger
    }

    // Decodable demands this initializer, so it cannot be marked unavailable; the test never decodes the automation.
    // swiftlint:disable:next unavailable_function
    init(from decoder: any Decoder) throws { fatalError("not decoded in tests") }

    func encode(to encoder: any Encoder) throws {}

    func shouldTrigger(with event: HomeEvent, using homeManager: HomeManagable) async throws -> Bool {
        guard case .change(let item) = event, item.key == key else { return false }
        onTrigger(item)
        return false
    }

    func execute(using homeManager: HomeManagable) async throws {}
}
