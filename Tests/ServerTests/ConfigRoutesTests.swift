//
//  ConfigRoutesTests.swift
//  HomeAutomationServer
//

import Foundation
import HAApplicationLayer
@testable import HAImplementations
@testable import HAModels
@testable import ServerKit
import StarActorSystem
import XCTVapor

/// The routes that change the stored config: toggling an automation and deploying a config.
final class ConfigRoutesTests: XCTestCase {
    var app: Application!
    private var loop: Task<Void, Never>!
    private let token = "config-routes-test-token"
    private let oldLocation = Location(latitude: 1, longitude: 2)
    private let newLocation = Location(latitude: 5, longitude: 6)

    private func start(configService: HomeAutomationConfigService, automations: [any Automatable] = []) async throws {
        app = try await Application.make(.testing)
        app.environment.arguments = ["serve"]
        app.authToken = token
        app.authDisabled = false
        app.homeAutomationConfigService = configService
        app.starActorSystem = StarActorSystem(name: "config-routes-tests")
        app.homeManager = await HomeManager(getAdapter: { nil },
                                            storageRepo: MemoryStorage(),
                                            notificationSender: SilentSender(),
                                            location: configService)
        app.automationService = try AutomationService(using: app.homeManager, runs: NoRuns(), automations: automations, repository: configService)
        loop = app.startEventLoop()
        try routes(app)
    }

    override func tearDown() async throws {
        loop?.cancel()
        try await app?.asyncShutdown()
        app = nil
    }

    private func post(_ path: String, body: String? = nil) async throws -> HTTPStatus {
        var status: HTTPStatus = .internalServerError
        let token = token
        try await app.test(.POST,
                           path,
                           beforeRequest: { req in
            req.headers.add(name: .authorization, value: "Bearer \(token)")
            if let body {
                req.headers.contentType = .json
                req.body = ByteBuffer(string: body)
            }
        }, afterResponse: { res async in
            status = res.status
        })
        return status
    }

    func testTogglingWhileTheStoredConfigIsIncompleteAnswersConflictAndKeepsTheState() async throws {
        let persisted = Counter()
        let service = HomeAutomationConfigService(readReport: .unreadable, persist: { _ in await persisted.increment() })
        try await start(configService: service, automations: [MaintenanceAutomation("Nightly", at: Time(hour: 3, minute: 0))])

        let status = try await post("/config/automations/Nightly/deactivate")

        XCTAssertEqual(status, .conflict)
        let automations = await app.automationService.automations
        XCTAssertTrue(automations.first { $0.name == "Nightly" }?.isActive == true)
        let count = await persisted.value
        XCTAssertEqual(count, 0)
    }

    func testTogglingWithACompleteConfigStillWorks() async throws {
        let service = HomeAutomationConfigService(persist: { _ in })
        try await start(configService: service, automations: [MaintenanceAutomation("Nightly", at: Time(hour: 3, minute: 0))])

        let status = try await post("/config/automations/Nightly/deactivate")

        XCTAssertEqual(status, .ok)
        let automations = await app.automationService.automations
        XCTAssertTrue(automations.first { $0.name == "Nightly" }?.isActive == false)
    }

    func testADeployThroughTheRouteChangesTheLocationWithoutRestart() async throws {
        let service = HomeAutomationConfigService(homes: [HomeLocation(home: "Zuhause", location: oldLocation)], persist: { _ in })
        try await start(configService: service)
        let before = await app.homeManager.getLocation(of: "Zuhause")
        XCTAssertEqual(before, oldLocation)

        let body = try utf8Text(JSONEncoder().encode(ConfigDTO(homes: [HomeLocation(home: "Zuhause", location: newLocation)], automations: [])))
        let status = try await post("/config?skipValidation=true", body: body)

        XCTAssertEqual(status, .ok)
        let after = await app.homeManager.getLocation(of: "Zuhause")
        XCTAssertEqual(after, newLocation)
    }
}

private actor Counter {
    private(set) var value = 0
    func increment() { value += 1 }
}
