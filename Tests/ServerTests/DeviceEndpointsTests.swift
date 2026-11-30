//
//  DeviceEndpointsTests.swift
//  HomeAutomationServer
//

import Fluent
import Foundation
import HAApplicationLayer
@testable import HAImplementations
@testable import HAModels
@testable import Server
@testable import StarActorSystem
import XCTVapor

/// The values per function, in memory.
struct MemoryFunctionStore: FunctionReadStore {
    var properties: [FunctionProperty] = []
    var readings: [UUID: [CharacteristicsType: [FunctionReading]]] = [:]

    func currentProperties() async throws -> [FunctionProperty] { properties }

    func history(ofFunction functionId: UUID,
                 characteristicType: CharacteristicsType,
                 from: Date?,
                 until: Date?,
                 limit: Int,
                 includePrevious: Bool) async throws -> FunctionHistoryPage {
        let all = (readings[functionId]?[characteristicType] ?? []).sorted { $0.timestamp > $1.timestamp }
        let inRange = all.filter { reading in (from.map { reading.timestamp >= $0 } ?? true) && (until.map { reading.timestamp < $0 } ?? true) }
        var page = Array(inRange.prefix(limit))
        // Readings of the instant the page ends on belong to it.
        if inRange.count > limit, let edge = page.last?.timestamp {
            page = inRange.filter { $0.timestamp >= edge }
        }
        let hasMore = page.count < inRange.count
        if !hasMore, includePrevious, let from, let previous = all.first(where: { $0.timestamp < from }) { page.append(previous) }
        return FunctionHistoryPage(items: page, hasMore: hasMore)
    }
}

/// HTTP in, JSON and status out: the device list, one device, the history of a property over its function.
final class DeviceEndpointsTests: XCTestCase {
    var app: Application!
    private let token = "device-endpoints-token"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private let home = UUID(), groundFloor = UUID(), flur = UUID(), bad = UUID(), zoneEG = UUID(), zoneOG = UUID()
    private let motionDevice = UUID(), motionFunction = UUID(), motionBattery = UUID()
    private let deadDevice = UUID(), deadBattery = UUID()
    private let silentDevice = UUID(), silentBattery = UUID()
    private let lampDevice = UUID(), lampFunction = UUID()

    private func snapshot() -> DirectorySnapshot {
        var snapshot = DirectorySnapshot()
        snapshot.homes = [DirectoryHome(id: home, name: "Zuhause")]
        snapshot.rooms = [DirectoryRoom(id: flur, homeID: home, name: "Flur"), DirectoryRoom(id: bad, homeID: home, name: "Bad")]
        snapshot.zones = [DirectoryZone(id: zoneEG, homeID: home, name: "EG", roomIDs: [flur, bad]),
                          DirectoryZone(id: zoneOG, homeID: home, name: "OG", roomIDs: [flur])]
        func device(_ id: UUID, _ name: String) -> DirectoryDevice {
            DirectoryDevice(id: id, homeID: home, name: name, manufacturer: nil, model: nil, category: "Sensor", firstSeen: now, lastSeen: now)
        }
        snapshot.devices = [device(motionDevice, "Eve Motion"), device(deadDevice, "Rauchmelder"), device(silentDevice, "Neuer Melder"), device(lampDevice, "Lampe")]
        snapshot.functions = [
            DirectoryFunction(id: motionFunction, deviceID: motionDevice, kind: .motionSensor, name: "Bewegung", lastSeen: now),
            DirectoryFunction(id: motionBattery, deviceID: motionDevice, kind: .battery, name: "Batterie", lastSeen: now),
            DirectoryFunction(id: deadBattery, deviceID: deadDevice, kind: .battery, name: "Batterie", lastSeen: now),
            DirectoryFunction(id: silentBattery, deviceID: silentDevice, kind: .battery, name: "Batterie", lastSeen: now),
            DirectoryFunction(id: lampFunction, deviceID: lampDevice, kind: .light, name: "Licht", lastSeen: now)
        ]
        let early = now.addingTimeInterval(-30 * 86400)
        snapshot.placements = [
            DirectoryPlacement(id: UUID(), deviceID: motionDevice, roomID: bad, from: early, until: now.addingTimeInterval(-10 * 86400)),
            DirectoryPlacement(id: UUID(), deviceID: motionDevice, roomID: flur, from: now.addingTimeInterval(-10 * 86400), until: nil),
            DirectoryPlacement(id: UUID(), deviceID: deadDevice, roomID: bad, from: early, until: nil),
            DirectoryPlacement(id: UUID(), deviceID: silentDevice, roomID: bad, from: early, until: nil),
            DirectoryPlacement(id: UUID(), deviceID: lampDevice, roomID: bad, from: early, until: nil)
        ]
        return snapshot
    }

    private func store() -> MemoryFunctionStore {
        var store = MemoryFunctionStore()
        store.properties = [
            FunctionProperty(functionId: motionBattery, characteristicType: "batterySensor", value: .number(42), timestamp: now.addingTimeInterval(-3600), lastReport: now.addingTimeInterval(-60)),
            FunctionProperty(functionId: motionFunction, characteristicType: "motionSensor", value: .bool(true), timestamp: now.addingTimeInterval(-30), lastReport: nil),
            FunctionProperty(functionId: deadBattery, characteristicType: "batterySensor", value: .number(7), timestamp: now.addingTimeInterval(-13 * 3600), lastReport: now.addingTimeInterval(-13 * 3600)),
            FunctionProperty(functionId: lampFunction, characteristicType: "switcher", value: .bool(true), timestamp: now, lastReport: nil)
        ]
        let batteryReadings = (0..<5).map {
            FunctionReading(functionId: motionBattery, timestamp: now.addingTimeInterval(Double(-$0) * 86400), number: Double(50 - $0), text: nil)
        }
        store.readings = [motionBattery: [.batterySensor: batteryReadings]]
        return store
    }

    override func setUp() async throws {
        app = try await Application.make(.testing)
        app.environment.arguments = ["serve"]
        app.authToken = token
        app.authDisabled = false
        app.homeAutomationConfigService = HomeAutomationConfigService(persist: { _ in })
        app.automationService = try await makeAutomationService(automations: [])
        app.starActorSystem = StarActorSystem(name: "device-endpoint-tests")
        app.databases.use(InMemoryDatabaseConfiguration(), as: DatabaseID(string: "in-memory"), isDefault: true)
        let now = now
        app.deviceCatalog = DeviceCatalog(directory: InMemoryDeviceDirectory(snapshot()), store: store(), now: { now })
        try routes(app)
    }

    override func tearDown() async throws {
        try await app.asyncShutdown()
        app = nil
    }

    private func get(_ path: String) async throws -> (HTTPStatus, Any) {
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
        let json = body.isEmpty ? NSNull() : (try? JSONSerialization.jsonObject(with: body)) ?? NSNull()
        return (status, json)
    }

    private func devices() async throws -> [String: [String: Any]] {
        let (status, json) = try await get("/devices")
        XCTAssertEqual(status, .ok)
        let list = try XCTUnwrap(json as? [[String: Any]])
        return Dictionary(uniqueKeysWithValues: try list.map { (try XCTUnwrap($0["name"] as? String), $0) })
    }

    func testListCarriesBatteryRoomZonesAndReachability() async throws {
        let list = try await devices()
        XCTAssertEqual(list.count, 4)

        let motion = try XCTUnwrap(list["Eve Motion"])
        XCTAssertEqual(motion["batteryLevel"] as? Int, 42)
        XCTAssertEqual(motion["hasBattery"] as? Bool, true)
        XCTAssertEqual(motion["isReachable"] as? Bool, true)
        XCTAssertEqual(motion["roomName"] as? String, "Flur")
        XCTAssertEqual(motion["zoneNames"] as? [String], ["EG", "OG"])
        XCTAssertEqual(motion["homeName"] as? String, "Zuhause")
    }

    func testBatteryReportOlderThanTwelveHoursIsUnreachable() async throws {
        let all = try await devices(); let dead = try XCTUnwrap(all["Rauchmelder"])
        XCTAssertEqual(dead["isReachable"] as? Bool, false)
        XCTAssertEqual(dead["batteryLevel"] as? Int, 7)
        XCTAssertNotNil(dead["lastSeen"])
    }

    func testBatteryWithoutAnyValueIsUnreachableWithoutLevel() async throws {
        let all = try await devices(); let silent = try XCTUnwrap(all["Neuer Melder"])
        XCTAssertEqual(silent["hasBattery"] as? Bool, true)
        XCTAssertEqual(silent["isReachable"] as? Bool, false)
        XCTAssertNil(silent["batteryLevel"])
        XCTAssertNil(silent["lastSeen"])
    }

    func testDeviceWithoutBatteryIsReachable() async throws {
        let all = try await devices(); let lamp = try XCTUnwrap(all["Lampe"])
        XCTAssertEqual(lamp["hasBattery"] as? Bool, false)
        XCTAssertEqual(lamp["isReachable"] as? Bool, true)
    }

    func testDeviceDetailHasPropertiesAndPlacements() async throws {
        let (status, json) = try await get("/devices/\(motionDevice.uuidString)")
        XCTAssertEqual(status, .ok)
        let detail = try XCTUnwrap(json as? [String: Any])
        let properties = try XCTUnwrap(detail["properties"] as? [[String: Any]])
        XCTAssertEqual(Set(properties.compactMap { $0["valueKind"] as? String }), ["batterySensor", "motionSensor"])
        let placements = try XCTUnwrap(detail["placements"] as? [[String: Any]])
        XCTAssertEqual(placements.compactMap { $0["roomName"] as? String }, ["Bad", "Flur"])
        XCTAssertNil(placements.last?["until"])
    }

    func testUnknownDeviceIsNotFound() async throws {
        let (status, _) = try await get("/devices/\(UUID().uuidString)")
        XCTAssertEqual(status, .notFound)
    }

    func testHistoryOfAPropertyOverTheFunction() async throws {
        let start = ISO8601DateFormatter().string(from: now.addingTimeInterval(-2.5 * 86400))
        let (status, json) = try await get("/functions/\(motionBattery.uuidString)/history?characteristicType=batterySensor&startDate=\(start)")
        XCTAssertEqual(status, .ok)
        let items = try XCTUnwrap((json as? [String: Any])?["items"] as? [[String: Any]])
        XCTAssertEqual(items.compactMap { $0["value"] as? Int }, [50, 49, 48])
    }

    func testHistoryIncludesThePreviousReadingWhenAsked() async throws {
        let start = ISO8601DateFormatter().string(from: now.addingTimeInterval(-2.5 * 86400))
        let (_, json) = try await get("/functions/\(motionBattery.uuidString)/history?characteristicType=batterySensor&startDate=\(start)&includePrevious=true")
        let items = try XCTUnwrap((json as? [String: Any])?["items"] as? [[String: Any]])
        XCTAssertEqual(items.compactMap { $0["value"] as? Int }, [50, 49, 48, 47])
    }

    func testHistoryPagesWithTheCursor() async throws {
        let (_, first) = try await get("/functions/\(motionBattery.uuidString)/history?characteristicType=batterySensor&limit=2")
        let page = try XCTUnwrap(first as? [String: Any])
        XCTAssertEqual((page["items"] as? [[String: Any]])?.compactMap { $0["value"] as? Int }, [50, 49])
        let cursor = try XCTUnwrap(page["nextCursor"] as? String)
        let (_, second) = try await get("/functions/\(motionBattery.uuidString)/history?characteristicType=batterySensor&limit=2&cursor=\(cursor)")
        XCTAssertEqual(((second as? [String: Any])?["items"] as? [[String: Any]])?.compactMap { $0["value"] as? Int }, [48, 47])
    }

    func testHistoryDoesNotLoseReadingsOfTheInstantAPageEndsOn() async throws {
        // Three readings share the oldest instant; the page limit cuts through them.
        let instant = now.addingTimeInterval(-10 * 86400)
        var store = store()
        let ties = (0..<3).map { FunctionReading(functionId: motionBattery, timestamp: instant, number: Double(10 + $0), text: nil) }
        store.readings[motionBattery]?[.batterySensor]? += ties
        app.deviceCatalog = DeviceCatalog(directory: InMemoryDeviceDirectory(snapshot()), store: store, now: { [now] in now })
        let (_, first) = try await get("/functions/\(motionBattery.uuidString)/history?characteristicType=batterySensor&limit=5")
        let page = try XCTUnwrap(first as? [String: Any])
        // 5 newer readings fill the page; the next page holds all three of the tied instant.
        let cursor = try XCTUnwrap(page["nextCursor"] as? String)
        let (_, second) = try await get("/functions/\(motionBattery.uuidString)/history?characteristicType=batterySensor&limit=2&cursor=\(cursor)")
        let items = try XCTUnwrap((second as? [String: Any])?["items"] as? [[String: Any]])
        XCTAssertEqual(Set(items.compactMap { $0["value"] as? Int }), [10, 11, 12])
        XCTAssertNil((second as? [String: Any])?["nextCursor"] as? String)
    }

    func testAMalformedIdIsABadRequest() async throws {
        let (deviceStatus, _) = try await get("/devices/not-a-uuid")
        XCTAssertEqual(deviceStatus, .badRequest)
        let (historyStatus, _) = try await get("/functions/not-a-uuid/history?characteristicType=batterySensor")
        XCTAssertEqual(historyStatus, .badRequest)
    }

    func testHistoryRejectsAnUnknownCharacteristicType() async throws {
        let (status, _) = try await get("/functions/\(motionBattery.uuidString)/history?characteristicType=nope")
        XCTAssertEqual(status, .badRequest)
    }
}
