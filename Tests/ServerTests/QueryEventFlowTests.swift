//
//  QueryEventFlowTests.swift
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

/// A probe that fires on a report whose property fits its query, and records which automation ran for which property.
private struct QueryProbe: Automatable {
    var isActive = true
    let name: String
    let query: FunctionQuery
    var recordsRuns: Bool { false }

    static let recorder = ProbeRecorder()

    func shouldTrigger(with event: HomeEvent, using homeManager: HomeManagable) async throws -> Bool {
        guard case .change(let reading) = event else { return false }
        return query.matches(reading)
    }

    func execute(using homeManager: HomeManagable) async throws {
        guard case .change(let reading)? = AutomationRunContext.event else { return }
        await Self.recorder.record(name, device: reading.place.device?.name ?? "", room: reading.place.room?.name ?? "")
    }
}

private actor ProbeRecorder {
    private(set) var runs: [String] = []

    func record(_ automation: String, device: String, room: String) {
        runs.append("\(automation): \(device) in \(room)")
    }

    func reset() { runs = [] }
}

/// Spec 001, test seam 1 for the queries of automations: raw reports go in over the adapter link, the AdapterBridge emits
/// them, the loop distributes them to every automation, and `shouldTrigger` decides by the query (ADR-010).
final class QueryEventFlowTests: XCTestCase {
    private var app: Application!
    private var loop: Task<Void, Never>?
    private var adapter: RecordingLink!
    private var bridge: AdapterBridge!
    private var homeManager: HomeManager!
    private let store = InMemoryDeviceDirectory()
    private var syncedAt = Date(timeIntervalSince1970: 1_800_000_000)

    private static func motionAccessory(_ name: String, id: String) -> HomeKitInventory.Accessory {
        // a serial number: the directory knows the sensor again in another room and moves it instead of making a new device
        .init(name: name,
              category: "Sensor",
              isReachable: true,
              services: [
            .init(type: "00000085-0000-1000-8000-0026BB765291",
                  typeDescription: "Motion Sensor",
                  name: "Motion",
                  isPrimary: true,
                  characteristics: [.init(type: "00000022-0000-1000-8000-0026BB765291",
                  typeDescription: "Motion Detected",
                                          isReadable: true,
                                          isNotifiable: true,
                                          isWritable: false,
                                          uniqueIdentifier: "C-\(id)")],
                  uniqueIdentifier: "S-\(id)")
              ], serialNumber: "SN-\(id)",
            uniqueIdentifier: "A-\(id)")
    }

    private static func lamp(_ name: String, id: String) -> HomeKitInventory.Accessory {
        .init(name: name,
              category: "Lightbulb",
              isReachable: true,
              services: [
            .init(type: "00000043-0000-1000-8000-0026BB765291",
                  typeDescription: "Lightbulb",
                  name: "Lamp",
                  isPrimary: true,
                  characteristics: [
                .init(type: "00000025-0000-1000-8000-0026BB765291",
                      typeDescription: "Power State",
                      isReadable: true,
                      isNotifiable: true,
                      isWritable: true,
                      uniqueIdentifier: "C-\(id)",
                      format: "bool")
                  ], uniqueIdentifier: "S-\(id)")
              ], uniqueIdentifier: "A-\(id)")
    }

    /// Two rooms; the first motion sensor stands in `room` (a test moves it by calling this with another room).
    private static func inventory(motionIn room: String) -> HomeKitInventory {
        let office = HomeKitInventory.Room(name: "Büro",
                                            accessories: [lamp("Lampe A", id: "LA"), lamp("Lampe B", id: "LB")] + (room == "Büro" ? [motionAccessory("Melder", id: "M1")] : []),
                                           uniqueIdentifier: "R-OFFICE")
        let hall = HomeKitInventory.Room(name: "Flur",
                                         accessories: [motionAccessory("Flur-Melder", id: "M2")] + (room == "Flur" ? [motionAccessory("Melder", id: "M1")] : []),
                                         uniqueIdentifier: "R-HALL")
        return HomeKitInventory(homes: [.init(name: "Zuhause", rooms: [office, hall], uniqueIdentifier: "H-1")])
    }

    private func report(_ id: String, _ isOn: Bool, type: String, at second: Double = 1000) throws -> RawReport {
        try JSONDecoder().decode(RawReport.self, from: Data("""
        {"address":{"accessory":"A-\(id)","service":"S-\(id)","characteristic":"C-\(id)"},"type":"\(type)","value":{"bool":{"_0":\(isOn)}},"timestamp":\(second)}
        """.utf8))
    }

    private let motionType = "00000022-0000-1000-8000-0026BB765291"

    private func start(_ automations: [any Automatable]) async throws {
        app = try await Application.make(.testing)
        app.starActorSystem = StarActorSystem(name: "query-flow-tests")
        adapter = RecordingLink()
        bridge = AdapterBridge(adapter: adapter, emit: { [app] in app?.homeEventSink.yield($0) })
        try await setInventory(Self.inventory(motionIn: "Büro"))
        let system = app.starActorSystem
        let proxy = try HomeKitCommandReceiver.resolve(id: .homeKitCommandReceiver, using: system)
        let bridged = BridgedAdapter(actorSystem: system, bridge: bridge, proxy: proxy)
        homeManager = await HomeManager(getAdapter: { bridged },
                                        storageRepo: MemoryStorage(),
                                        notificationSender: SilentSender(),
                                        location: Location(latitude: 52.52, longitude: 13.405),
                                        directory: bridge,
                                        onReportedChange: { [app] in app?.homeEventSink.yield(.change($0)) })
        let service = try AutomationService(using: homeManager, runs: NoRuns(), automations: automations)
        let (stream, continuation) = AsyncStream.makeStream(of: HomeInput.self)
        app.homeEventsStream = stream
        app.homeEventsContinuation = continuation
        let job = HomeEventProcessingJob(gauge: app.eventLoopGauge, homeEventsStream: stream, automationService: service, homeManager: homeManager)
        loop = Task { await job.run() }
        await QueryProbe.recorder.reset()
    }

    /// HomeKit has a new inventory: the bridge learns it and the directory is synced, as the server does; a moved device gets a
    /// new placement from this moment on.
    private func setInventory(_ inventory: HomeKitInventory) async throws {
        await bridge.update(inventory: inventory)
        syncedAt = syncedAt.addingTimeInterval(60)
        await bridge.apply(directory: try await AdapterBridgeTests.syncedDirectory(of: inventory, in: store, at: syncedAt))
    }

    override func tearDown() async throws {
        loop?.cancel()
        try await app?.asyncShutdown()
        app = nil
    }

    private func receiver() -> HomeEventReceiver {
        let system = app.starActorSystem
        return HomeEventReceiver(report: { [bridge] in await bridge.unwrapped.receive($0) }, actorSystem: system)
    }

    private func waitForRuns(_ count: Int) async {
        for _ in 0..<400 {
            if await QueryProbe.recorder.runs.count >= count { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Fewer than \(count) runs")
    }

    private func officeMotion(_ name: String) -> QueryProbe {
        QueryProbe(name: name, query: FunctionQuery(home: "Zuhause", room: "Büro", kind: .motionSensor))
    }

    private func hallMotion(_ name: String) -> QueryProbe {
        QueryProbe(name: name, query: FunctionQuery(home: "Zuhause", room: "Flur", kind: .motionSensor))
    }

    func testAReportOfADeviceInTheRoomTriggersTheAutomationOfThatRoomAndNotOfAnother() async throws {
        try await start([officeMotion("office"), hallMotion("hall")])

        try await receiver().process(reports: [report("M1", true, type: motionType)])
        await waitForRuns(1)

        let runs = await QueryProbe.recorder.runs
        XCTAssertEqual(runs, ["office: Melder in Büro"])
    }

    /// The hard rule (spec 001): a report of a device that was moved never triggers an automation of its old room.
    func testAReportOfAMovedDeviceDoesNotTriggerTheAutomationOfTheOldRoom() async throws {
        try await start([officeMotion("office"), hallMotion("hall")])
        // HomeKit has the sensor in the hallway now, the next inventory says so
        try await setInventory(Self.inventory(motionIn: "Flur"))

        try await receiver().process(reports: [report("M1", true, type: motionType)])
        // a report of the hallway's own sensor follows: its trigger proves the first one was decided before
        try await receiver().process(reports: [report("M2", true, type: motionType, at: 1001)])
        await waitForRuns(2)

        let runs = Set(await QueryProbe.recorder.runs)
        XCTAssertEqual(runs, ["hall: Melder in Flur", "hall: Flur-Melder in Flur"])
        XCTAssertFalse(runs.contains { $0.hasPrefix("office") })
    }

    func testEveryDeviceThatFitsTheQueryTriggers() async throws {
        try await start([hallMotion("hall")])
        try await setInventory(Self.inventory(motionIn: "Flur"))

        try await receiver().process(reports: [report("M1", true, type: motionType), report("M2", true, type: motionType, at: 1001)])
        await waitForRuns(2)

        let runs = Set(await QueryProbe.recorder.runs)
        XCTAssertEqual(runs, ["hall: Melder in Flur", "hall: Flur-Melder in Flur"])
    }

    func testACommandToAQueryReachesEveryDeviceThatFits() async throws {
        try await start([])
        let lamps = FunctionQuery(home: "Zuhause", room: "Büro", kind: .switcher)

        await homeManager.perform(.turnOn(lamps))

        let writes = Set(await adapter.writes.map(\.characteristic))
        XCTAssertEqual(writes, ["C-LA", "C-LB"])
    }

    func testACommandToAQueryOfAnotherHomeReachesNothing() async throws {
        try await start([])

        await homeManager.perform(.turnOn(FunctionQuery(home: "Ferienhaus", room: "Büro", kind: .switcher)))

        let writes = await adapter.writes
        XCTAssertTrue(writes.isEmpty)
    }

    func testASwappedDeviceNeedsNoChangeOfTheConfiguration() async throws {
        try await start([officeMotion("office")])
        // the old sensor is gone, a new one of another name stands in the room
        let swapped = HomeKitInventory(homes: [.init(name: "Zuhause",
                                                     rooms: [
            .init(name: "Büro", accessories: [Self.motionAccessory("Neuer Melder", id: "M9")], uniqueIdentifier: "R-OFFICE")
                                                     ], uniqueIdentifier: "H-1")])
        try await setInventory(swapped)

        try await receiver().process(reports: [report("M9", true, type: motionType)])
        await waitForRuns(1)

        let runs = await QueryProbe.recorder.runs
        XCTAssertEqual(runs, ["office: Neuer Melder in Büro"])
    }
}
