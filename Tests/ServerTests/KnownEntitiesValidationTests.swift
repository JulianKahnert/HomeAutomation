//
//  KnownEntitiesValidationTests.swift
//  HomeAutomationServer
//

import Distributed
import Fluent
import Foundation
import HAApplicationLayer
@testable import HAImplementations
@testable import HAModels
@testable import Server
import StarActorSystem
import XCTVapor

/// A deploy is validated against the entities HomeKit knows, not against readable values: a sleeping battery
/// sensor is known but cannot answer a read.
final class KnownEntitiesValidationTests: XCTestCase {
    var app: Application!
    private var loop: Task<Void, Never>!
    private let token = "known-entities-test-token"
    private let contact = EntityId(placeId: "room", name: "contact", characteristicsName: nil, characteristic: .contactSensor)
    private let battery = EntityId(placeId: "room", name: "contact", characteristicsName: nil, characteristic: .batterySensor)

    override func setUp() async throws {
        app = try await Application.make(.testing)
        app.environment.arguments = ["serve"]
        app.authToken = token
        app.authDisabled = false
        app.homeAutomationConfigService = HomeAutomationConfigService(location: Location(latitude: 52.52, longitude: 13.405), persist: { _ in })
        app.automationService = try await makeAutomationService(automations: [])
        app.starActorSystem = StarActorSystem(name: "known-entities-tests")
        app.databases.use(InMemoryDatabaseConfiguration(), as: DatabaseID(string: "in-memory"), isDefault: true)
        await useAdapter(knowing: [])
        loop = app.startEventLoop()
        try routes(app)
    }

    override func tearDown() async throws {
        loop.cancel()
        try await app.asyncShutdown()
        app = nil
    }

    private func useAdapter(knowing known: Set<EntityId>) async {
        let adapter = KnownEntitiesAdapter(actorSystem: LocalTestingDistributedActorSystem(), known: known)
        app.homeManager = await HomeManager(getAdapter: { adapter },
                                            storageRepo: MemoryStorage(),
                                            notificationSender: SilentSender(),
                                            location: Location(latitude: 52.52, longitude: 13.405))
    }

    private func deploy(contact: EntityId, battery: EntityId?) async throws -> HTTPStatus {
        let window = WindowOpen("window", windowContact: ContactSensorDevice(contactSensorId: contact, batterySensorId: battery))
        let dto = ConfigDTO(location: Location(latitude: 52.52, longitude: 13.405), automations: [AnyAutomation.create(from: window)])
        let body = try JSONEncoder().encode(dto)
        var status: HTTPStatus = .internalServerError
        let token = token
        let request: @Sendable (inout XCTHTTPRequest) throws -> Void = { req in
            req.headers.add(name: .authorization, value: "Bearer \(token)")
            req.headers.contentType = .json
            req.body = ByteBuffer(data: body)
        }
        try await app.test(.POST, "/config", beforeRequest: request, afterResponse: { res async in status = res.status })
        return status
    }

    func testDeployPassesWhenTheEntitiesAreKnownEvenIfNoneCanBeRead() async throws {
        await useAdapter(knowing: [contact, battery])
        let status = try await deploy(contact: contact, battery: battery)
        XCTAssertEqual(status, .ok)
    }

    func testDeployIsRefusedForAnEntityHomeKitDoesNotKnow() async throws {
        await useAdapter(knowing: [EntityId(placeId: "room", name: "contakt", characteristicsName: nil, characteristic: .contactSensor)])
        let status = try await deploy(contact: contact, battery: nil)
        XCTAssertEqual(status, .unprocessableEntity)
    }

    func testDeployChecksTheBatteryEntityAgainstTheKnownEntities() async throws {
        await useAdapter(knowing: [contact])
        let status = try await deploy(contact: contact, battery: battery)
        XCTAssertEqual(status, .unprocessableEntity)
    }
}

/// An adapter that lists known entities and reads nothing.
private distributed actor KnownEntitiesAdapter: EntityAdapterable {
    typealias ActorSystem = LocalTestingDistributedActorSystem

    private let known: Set<EntityId>

    init(actorSystem: ActorSystem, known: Set<EntityId>) {
        self.actorSystem = actorSystem
        self.known = known
    }

    distributed func getAllEntitiesLive() async -> [EntityStorageItem] { [] }
    distributed func knownEntityIds() async throws -> Set<EntityId> { known }
    distributed func perform(_ action: HomeManagableAction) async throws {}
    distributed func trigger(scene sceneName: String) async throws {}
    distributed func listThermostats() async throws -> [Thermostat] { [] }
    distributed func readThermostat(_ thermostat: Thermostat) async throws -> [EntityStorageItem] { [] }
}
