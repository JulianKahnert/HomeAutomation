//
//  AdapterEventFlowTests.swift
//  HomeAutomationServer
//

import Adapter
import Foundation
import HAApplicationLayer
import HAHomeKitModels
@testable import HAImplementations
@testable import HAModels
@testable import ServerKit
import Shared
import StarActorSystem
import XCTVapor

/// Spec 001, test seam 1 through the event loop: a recorded raw report goes in over the adapter link's receiver, the
/// AdapterBridge emits it into the event stream, the loop stores the measurement; a command goes out as the raw write
/// to the adapter. No HomeKit, no database.
final class AdapterEventFlowTests: XCTestCase {
    private var app: Application!
    private var storage: MemoryStorage!
    private var loop: Task<Void, Never>?
    private var adapter: RecordingLink!
    private var bridge: AdapterBridge!
    private var homeManager: HomeManager!
    private var bridged: BridgedAdapter!

    private var lamp: PropertyKey!
    private var motion: PropertyKey!

    override func setUp() async throws {
        app = try await Application.make(.testing)
        let system = StarActorSystem(name: "event-flow-tests")
        app.starActorSystem = system
        storage = MemoryStorage()
        adapter = RecordingLink()
        bridge = AdapterBridge(adapter: adapter, emit: { [app] in app?.homeEventSink.yield($0) })
        try await AdapterBridgeTests.connect(bridge)
        lamp = try await AdapterBridgeTests.key(in: bridge, device: "Lamp", function: "Lamp", .switcher)
        motion = try await AdapterBridgeTests.key(in: bridge, device: "Eve Motion", function: "Motion", .motionSensor)

        let proxy = try HomeKitCommandReceiver.resolve(id: .homeKitCommandReceiver, using: system)
        bridged = BridgedAdapter(actorSystem: system, bridge: bridge, proxy: proxy)
        homeManager = await HomeManager(getAdapter: { [bridged] in bridged },
                                        storageRepo: storage,
                                        notificationSender: SilentSender(),
                                        location: Location(latitude: 52.52, longitude: 13.405),
                                        directory: bridge,
                                        onReportedChange: { [app] in app?.homeEventSink.yield(.change($0)) })
        app.homeManager = homeManager
        let service = try await makeAutomationService(automations: [])
        app.automationService = service
        let (stream, continuation) = AsyncStream.makeStream(of: HomeInput.self)
        app.homeEventsStream = stream
        app.homeEventsContinuation = continuation
        let job = HomeEventProcessingJob(gauge: app.eventLoopGauge, homeEventsStream: stream, automationService: service, homeManager: homeManager)
        loop = Task { await job.run() }
    }

    override func tearDown() async throws {
        loop?.cancel()
        try await app.asyncShutdown()
        app = nil
    }

    private func recordedReport(_ json: String) throws -> RawReport {
        try JSONDecoder().decode(RawReport.self, from: Data(json.utf8))
    }

    /// The receiver the adapter calls over the link, handing its reports to the bridge as the server does.
    private func receiver() -> HomeEventReceiver {
        HomeEventReceiver(report: { [bridge] in await bridge.unwrapped.receive($0) }, actorSystem: app.starActorSystem)
    }

    func testARawReportOverTheLinkEndsAsAStoredMeasurement() async throws {
        let report = try recordedReport(#"""
        {"address":{"accessory":"A-MOTION","service":"S-MOTION","characteristic":"C-MOTION"},
         "type":"00000022-0000-1000-8000-0026BB765291","value":{"bool":{"_0":true}},"timestamp":1000}
        """#)

        try await receiver().process(reports: [report])
        await storage.waitForChanges(1)

        let stored = try await storage.getCurrent(motion)
        XCTAssertEqual(stored?.value, .bool(true))
        XCTAssertEqual(stored?.origin, .homekit)
    }

    func testTheReportsOfABatchAreStoredInTheOrderTheyCameIn() async throws {
        let powerOn = try recordedReport(#"{"address":{"accessory":"A-LAMP","service":"S-LAMP","characteristic":"C-POWER"},"type":"00000025-0000-1000-8000-0026BB765291","value":{"bool":{"_0":true}},"timestamp":1000}"#)
        let moved = try recordedReport(#"{"address":{"accessory":"A-MOTION","service":"S-MOTION","characteristic":"C-MOTION"},"type":"00000022-0000-1000-8000-0026BB765291","value":{"bool":{"_0":false}},"timestamp":1001}"#)

        try await receiver().process(reports: [powerOn, moved])
        await storage.waitForChanges(2)

        let order = await storage.addedKeys
        XCTAssertEqual(order, [lamp, motion])
    }

    func testACommandLeavesAsTheRawWriteToTheCharacteristicsAddress() async throws {
        await homeManager.perform(.turnOn(lamp))

        let writes = await adapter.writes
        XCTAssertEqual(writes, [RawWrite(characteristic: "C-POWER", value: .bool(true))])
    }

    func testTheDirectoryAndThermostatsAnswerFromTheInventory() async throws {
        let known = await bridge.entries().map(\.key)
        XCTAssertTrue(known.contains(lamp))
        let thermostats = try await bridged.listThermostats()
        XCTAssertTrue(thermostats.isEmpty, "the sample inventory has no Matter node")
    }
}

/// Records what the bridge sends to the adapter.
actor RecordingLink: RawAdapting {
    private(set) var writes: [RawWrite] = []
    func write(_ writes: [RawWrite]) async throws { self.writes += writes }
    func addToScene(_ entry: RawSceneEntry) async throws {}
    func read(_ request: RawReadRequest) async throws -> RawValue? { nil }
    func setSubscriptions(_ list: SubscriptionList) async throws {}
}
