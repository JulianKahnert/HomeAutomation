//
//  QueryValidationTests.swift
//  HomeAutomationServer
//

import Fluent
import Foundation
import HAApplicationLayer
@testable import HAImplementations
@testable import HAModels
@testable import ServerKit
import StarActorSystem
import XCTVapor

/// The HTTP seam of the deploy check (ADR-009): a deploy is checked against the directory in memory, not against what
/// the adapter can read right now. A query that fits no function refuses the deploy.
final class QueryValidationTests: XCTestCase {
    var app: Application!
    private var loop: Task<Void, Never>!
    private let token = "query-validation-test-token"
    private let contact = DeviceQuery(home: "Zuhause", room: "Küche", device: "Fenster")

    override func setUp() async throws {
        app = try await Application.make(.testing)
        app.environment.arguments = ["serve"]
        app.authToken = token
        app.authDisabled = false
        app.homeAutomationConfigService = HomeAutomationConfigService(persist: { _ in })
        app.automationService = try await makeAutomationService(automations: [])
        app.starActorSystem = StarActorSystem(name: "query-validation-tests")
        app.databases.use(InMemoryDatabaseConfiguration(), as: DatabaseID(string: "in-memory"), isDefault: true)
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

    private func directory(_ entries: [(home: String, room: String, device: String, function: String?, kind: CharacteristicsType)]) -> StaticFunctionDirectory {
        StaticFunctionDirectory(entries.map { entry in
            let query = FunctionQuery(home: HomeName(entry.home), room: RoomName(entry.room), kind: entry.kind, device: DeviceName(entry.device), function: entry.function.map { FunctionName($0) })
            return FunctionEntry(key: query.testKey, place: query.testPlace)
        })
    }

    private func deploy(_ query: DeviceQuery) async throws -> (status: HTTPStatus, body: String) {
        let window = WindowOpen("window", windowContact: WindowContactSensor(query: query))
        let dto = ConfigDTO(automations: [AnyAutomation.create(from: window)])
        let body = try JSONEncoder().encode(dto)
        var answer: (HTTPStatus, String) = (.internalServerError, "")
        let token = token
        let request: @Sendable (inout XCTHTTPRequest) throws -> Void = { req in
            req.headers.add(name: .authorization, value: "Bearer \(token)")
            req.headers.contentType = .json
            req.body = ByteBuffer(data: body)
        }
        try await app.test(.POST, "/config", beforeRequest: request, afterResponse: { res async in answer = (res.status, res.body.string) })
        return answer
    }

    func testDeployPassesWhenEveryQueryFitsAFunctionEvenIfNothingCanBeRead() async throws {
        app.functionDirectory = directory([("Zuhause", "Küche", "Fenster", nil, .contactSensor), ("Zuhause", "Küche", "Fenster", nil, .batterySensor)])

        let answer = try await deploy(contact)

        XCTAssertEqual(answer.status, .ok)
    }

    func testDeployPassesWhenSeveralFunctionsFitAQuery() async throws {
        app.functionDirectory = directory([("Zuhause", "Küche", "Fenster", nil, .contactSensor), ("Zuhause", "Küche", "Fenster 2", nil, .contactSensor),
                                           ("Zuhause", "Küche", "Fenster", nil, .batterySensor), ("Zuhause", "Küche", "Fenster 2", nil, .batterySensor)])

        let answer = try await deploy(.init(home: "Zuhause", room: "Küche"))

        XCTAssertEqual(answer.status, .ok)
    }

    func testDeployIsRefusedForAQueryWithoutAHitAndNamesIt() async throws {
        app.functionDirectory = directory([("Zuhause", "Küche", "Fenster links", nil, .contactSensor), ("Zuhause", "Küche", "Fenster links", nil, .batterySensor)])

        let answer = try await deploy(contact)

        XCTAssertEqual(answer.status, .unprocessableEntity)
        XCTAssertTrue(answer.body.contains("Zuhause | Küche | contactSensor | device: 'Fenster'"), answer.body)
    }

    func testDeployChecksTheBatteryQueryToo() async throws {
        app.functionDirectory = directory([("Zuhause", "Küche", "Fenster", nil, .contactSensor)])

        let answer = try await deploy(contact)

        XCTAssertEqual(answer.status, .unprocessableEntity)
        XCTAssertTrue(answer.body.contains("batterySensor"), answer.body)
    }

    func testAQueryOfAnotherHomeFitsNothing() async throws {
        app.functionDirectory = directory([("Ferienhaus", "Küche", "Fenster", nil, .contactSensor), ("Ferienhaus", "Küche", "Fenster", nil, .batterySensor)])

        let answer = try await deploy(contact)

        XCTAssertEqual(answer.status, .unprocessableEntity)
    }

    func testAnEmptyDirectoryRefusesTheDeployUnlessValidationIsSkipped() async throws {
        let refused = try await deploy(contact)
        XCTAssertEqual(refused.status, .unprocessableEntity)
    }
}
