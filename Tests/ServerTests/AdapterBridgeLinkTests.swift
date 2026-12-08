//
//  AdapterBridgeLinkTests.swift
//  HomeAutomationServer
//

import Foundation
import HAApplicationLayer
import HAHomeKitModels
@testable import HAModels
@testable import ServerKit
import Testing

/// The AdapterBridge with the adapter behind the link (ticket 005b): batches of raw reports, the reads the server
/// asks for (battery, temperature, humidity, the Matter valve of an Eve Thermo) and the inventory it classifies.
struct AdapterBridgeLinkTests {
    private let office = "Office"
    private let battery = "00000068-0000-1000-8000-0026BB765291"
    private let eveClusterAnswer = RawValue.list([.int(0x001D), .int(0x0201), .int(0x130A_FC01)])

    static let inventory = HomeKitInventory(homes: [.init(name: "Home",
                                                          rooms: [
        .init(name: "Office",
              accessories: [
            .init(name: "Eve Motion",
                  category: "Sensor",
                  isReachable: true,
                  services: [
                .init(type: "00000096-0000-1000-8000-0026BB765291",
                      typeDescription: "Battery",
                      name: "Battery",
                      isPrimary: false,
                      characteristics: [.init(type: "00000068-0000-1000-8000-0026BB765291",
                      typeDescription: "Battery Level",
                                              isReadable: true,
                                              isNotifiable: true,
                                              isWritable: false,
                                              uniqueIdentifier: "C-BAT")],
                      uniqueIdentifier: "S-BAT"),
                .init(type: "0000008A-0000-1000-8000-0026BB765291",
                typeDescription: "Temperature Sensor",
                name: "Temperature",
                isPrimary: false,
                      characteristics: [.init(type: "00000011-0000-1000-8000-0026BB765291",
                      typeDescription: "Current Temperature",
                                              isReadable: true,
                                              isNotifiable: true,
                                              isWritable: false,
                                              uniqueIdentifier: "C-TEMP")],
                      uniqueIdentifier: "S-TEMP"),
                .init(type: "00000085-0000-1000-8000-0026BB765291",
                typeDescription: "Motion Sensor",
                name: "Motion",
                isPrimary: true,
                      characteristics: [.init(type: "00000022-0000-1000-8000-0026BB765291",
                      typeDescription: "Motion Detected",
                                              isReadable: true,
                                              isNotifiable: true,
                                              isWritable: false,
                                              uniqueIdentifier: "C-MOTION")],
                      uniqueIdentifier: "S-MOTION")
                  ], uniqueIdentifier: "A-MOTION"),
            .init(name: "Eve Thermo",
            category: "Thermostat",
            isReachable: true,
            services: [
                .init(type: "000000BC-0000-1000-8000-0026BB765291",
                      typeDescription: "Heater Cooler",
                      name: "Thermo",
                      isPrimary: true,
                      characteristics: [.init(type: "00000012-0000-1000-8000-0026BB765291",
                      typeDescription: "Heating Threshold",
                                              isReadable: true,
                                              isNotifiable: true,
                                              isWritable: true,
                                              uniqueIdentifier: "C-TARGET",
                                              minimumValue: 5,
                                              maximumValue: 30)],
                      uniqueIdentifier: "S-THERMO")
            ], matterNodeID: "18446744073709551615",
                uniqueIdentifier: "A-THERMO"),
            .init(name: "Eve Room",
            category: "Sensor",
            isReachable: true,
            services: [
                .init(type: "0000008A-0000-1000-8000-0026BB765291",
                      typeDescription: "Temperature Sensor",
                      name: "Temperature",
                      isPrimary: true,
                      characteristics: [.init(type: "00000011-0000-1000-8000-0026BB765291",
                      typeDescription: "Current Temperature",
                                              isReadable: true,
                                              isNotifiable: true,
                                              isWritable: false,
                                              uniqueIdentifier: "C-ROOM")],
                      uniqueIdentifier: "S-ROOM")
            ], matterNodeID: "7",
                uniqueIdentifier: "A-ROOM")
              ], uniqueIdentifier: "R-OFFICE")
                                                          ], uniqueIdentifier: "H-HOME")])

    private func report(_ characteristic: String, accessory: String, service: String, type: String, _ value: RawValue) -> RawReport {
        RawReport(address: HomeKitAddress(accessory: accessory, service: service, characteristic: characteristic),
                  type: type,
                  value: value,
                  timestamp: Date(timeIntervalSince1970: 1000))
    }

    /// The Eve Thermo of the inventory as the bridge lists it now.
    private func thermo(of bridge: AdapterBridge) async throws -> Thermostat {
        try #require(await bridge.thermostats.first { $0.name == "Eve Thermo" })
    }

    private func bridge(_ adapter: ReadingAdapter, emit: @escaping @Sendable (HomeEvent) -> Void = { _ in }) async throws -> AdapterBridge {
        let bridge = AdapterBridge(adapter: adapter, emit: emit)
        try await AdapterBridgeTests.connect(bridge, inventory: Self.inventory)
        return bridge
    }

    // MARK: reports in batches

    @Test func aBatchOfRawReportsEmitsTheirChangesInOrder() async throws {
        let events = Events()
        let bridge = try await bridge(ReadingAdapter(), emit: events.append)
        await bridge.receive([
            report("C-BAT", accessory: "A-MOTION", service: "S-BAT", type: battery, .int(80)),
            report("C-MOTION", accessory: "A-MOTION", service: "S-MOTION", type: "00000022-0000-1000-8000-0026BB765291", .bool(true))
        ])
        let types = events.items.map(\.key.type)
        #expect(types == [.batterySensor, .motionSensor])
    }

    // MARK: the readings the adapter no longer polls

    @Test func aQueryOfKindsReadsBatteryTemperatureAndHumidity() async throws {
        let adapter = ReadingAdapter(answers: ["C-BAT": .int(55), "C-TEMP": .double(21.5), "C-ROOM": .double(19)])
        let bridge = try await bridge(adapter)

        let items = try await bridge.read(kinds: [.batterySensor, .temperatureSensor, .relativeHumiditySensor])

        #expect(items.count == 3)
        let byType = Dictionary(grouping: items, by: \.key.type)
        #expect(byType[.batterySensor]?.first?.value == .number(55))
        #expect(byType[.temperatureSensor]?.count == 2)
        #expect(await adapter.readRequests.count == 3, "the motion sensor and the thermostat's target are not polled")
    }

    @Test func aReadThatFailsIsLeftOut() async throws {
        let adapter = ReadingAdapter(answers: ["C-BAT": .int(55)], failing: ["C-TEMP", "C-ROOM"])
        let bridge = try await bridge(adapter)
        #expect(try await bridge.read(kinds: [.batterySensor, .temperatureSensor, .relativeHumiditySensor]).count == 1)
    }

    @Test func theDirectoryHoldsTheMappedPropertiesByWhereTheyStand() async throws {
        let bridge = try await bridge(ReadingAdapter())
        let entries = await bridge.entries()
        let battery = Place(home: "Home", room: RoomName(office), device: "Eve Motion", function: "Battery")
        #expect(entries.contains { $0.place == battery && $0.type == .batterySensor })
        #expect(entries.count == 7, "five from HomeKit, the valve and the offset of the Matter thermostat")
        // all of them count: both temperature functions fit one query, a query is narrowed by names
        #expect(await bridge.keys(matching: FunctionQuery(home: "Home", room: RoomName(office), kind: .temperatureSensor)).count == 2)
        #expect(await bridge.keys(matching: FunctionQuery(home: "Home", room: RoomName(office), kind: .temperatureSensor, device: "Eve Room")).count == 1)
        #expect(await bridge.keys(matching: FunctionQuery(home: "Elsewhere", room: RoomName(office), kind: .temperatureSensor)).isEmpty)
    }

    @Test func readAllAnswersTheItemsOfAllReadableProperties() async throws {
        let adapter = ReadingAdapter(answers: ["C-BAT": .int(10), "C-TEMP": .double(20), "C-ROOM": .double(18), "C-MOTION": .bool(false), "C-TARGET": .double(21)])
        let items = try await bridge(adapter).readAll()
        #expect(items.count == 5)
    }

    // MARK: the Eve valve over Matter

    @Test func onlyTheMatterAccessoriesWithAHeatingServiceAreThermostats() async throws {
        let bridge = try await bridge(ReadingAdapter())
        #expect(await bridge.thermostats.map(\.name) == ["Eve Thermo"])
    }

    @Test func theValveAndTheOffsetAreReadOverTheMatterAttributeRequest() async throws {
        let adapter = ReadingAdapter(matter: [
            EveMatterAttributes.serverListAttributeID: eveClusterAnswer,
            EveMatterAttributes.valvePositionAttributeID: .int(40),
            EveMatterAttributes.localTemperatureCalibrationAttributeID: .int(-5)
        ])
        let bridge = try await bridge(adapter)

        let items = try await bridge.read(try await thermo(of: bridge), now: Date(timeIntervalSince1970: 1000))

        let valve = try #require(items.first { $0.key.type == .valvePosition })
        #expect(valve.value == .number(40))
        let thermostat = await bridge.entries().first { $0.place.device == "Eve Thermo" && $0.place.function == "Thermo" }
        #expect(valve.key.function == thermostat?.key.function)
        #expect(items.first { $0.key.type == .temperatureCalibration }?.value == .number(-0.5))
        let requests = await adapter.readRequests
        guard case .matterAttribute(let address) = requests.first else { Issue.record("no Matter read"); return }
        #expect(address.home == "H-HOME")
        #expect(address.nodeID == "18446744073709551615")
        #expect(address.endpointID == 1)
    }

    /// What the Matter read yields is fed back through the HomeManager, which drops a value of a property the directory does
    /// not know: the valve and the offset of a Matter thermostat need a place, also when HomeKit lists no characteristic for them.
    @Test func theMatterValveAndOffsetHaveAPlaceInTheDirectory() async throws {
        let adapter = ReadingAdapter(matter: [
            EveMatterAttributes.serverListAttributeID: eveClusterAnswer,
            EveMatterAttributes.valvePositionAttributeID: .int(40),
            EveMatterAttributes.localTemperatureCalibrationAttributeID: .int(-5)
        ])
        let bridge = try await bridge(adapter)

        let items = try await bridge.read(try await thermo(of: bridge), now: Date(timeIntervalSince1970: 1000))

        #expect(items.count == 2)
        for item in items {
            let place = await bridge.place(of: item.key)
            #expect(place?.device == "Eve Thermo", "no place for \(item.key.type.rawValue)")
            #expect(place?.function == "Thermo")
        }
    }

    @Test func aMatterNodeWithoutTheThermostatClusterGivesNoItemsAndIsNotAskedAgain() async throws {
        let adapter = ReadingAdapter(matter: [EveMatterAttributes.serverListAttributeID: .list([.int(0x001D), .int(0x0402)])])
        let bridge = try await bridge(adapter)

        #expect(try await bridge.read(try await thermo(of: bridge)).isEmpty)
        #expect(await bridge.thermostats.isEmpty)
        #expect(await adapter.readRequests.count == 1)
    }

    @Test func aThermostatThatDoesNotAnswerThrows() async throws {
        let adapter = ReadingAdapter(matter: [EveMatterAttributes.serverListAttributeID: eveClusterAnswer], failing: ["matter"])
        let bridge = try await bridge(adapter)
        await #expect(throws: (any Error).self) { try await bridge.read(try await thermo(of: bridge)) }
    }

    /// One contract without an adapter: every read throws `noAdapter` (as a write does), none answers nothing.
    @Test func withoutAnAdapterEveryReadThrowsNoAdapter() async throws {
        let bridge = AdapterBridge(adapter: nil, emit: { _ in })
        try await AdapterBridgeTests.connect(bridge, inventory: Self.inventory)
        let key = try await AdapterBridgeTests.key(in: bridge, device: "Eve Room", function: "Temperature", .temperatureSensor)

        await #expect(throws: AdapterBridgeError.noAdapter) { try await bridge.read(key: key) }
        await #expect(throws: AdapterBridgeError.noAdapter) { try await bridge.readAll() }
        await #expect(throws: AdapterBridgeError.noAdapter) { try await bridge.read(kinds: [.batterySensor]) }
        await #expect(throws: AdapterBridgeError.noAdapter) { try await bridge.read(try await thermo(of: bridge)) }
    }

    @Test func aThermostatTheInventoryDoesNotKnowThrows() async throws {
        let bridge = try await bridge(ReadingAdapter())
        let stranger = Thermostat(function: FunctionID(), name: "Nobody")
        await #expect(throws: AdapterBridgeError.unknownThermostat(stranger)) { try await bridge.read(stranger) }
    }

    // MARK: the inventory

    @Test func theServerFillsInTheMappedTypeOfTheInventory() {
        let classified = HomeKitRules.standard.classifying(Self.inventory)
        let types = Dictionary(uniqueKeysWithValues: classified.rows.map { ($0.characteristic.uniqueIdentifier ?? "", $0.characteristic.mappedType) })
        #expect(types["C-BAT"] == .batterySensor)
        #expect(types["C-TEMP"] == .temperatureSensor)
        #expect(types["C-TARGET"] == .targetTemperature)
        #expect(Self.inventory.rows.allSatisfy { $0.characteristic.mappedType == nil }, "the adapter sends none")
    }
}

/// An adapter that answers reads from a table and records them.
private actor ReadingAdapter: RawAdapting {
    private(set) var readRequests: [RawReadRequest] = []
    private let answers: [String: RawValue]
    private let matter: [UInt32: RawValue]
    private let failing: Set<String>

    init(answers: [String: RawValue] = [:], matter: [UInt32: RawValue] = [:], failing: Set<String> = []) {
        self.answers = answers
        self.matter = matter
        self.failing = failing
    }

    struct Unreachable: Error {}

    func write(_ writes: [RawWrite]) async throws {}
    func addToScene(_ entry: RawSceneEntry) async throws {}
    func setSubscriptions(_ list: SubscriptionList) async throws {}

    func read(_ request: RawReadRequest) async throws -> RawValue? {
        readRequests.append(request)
        switch request {
        case .characteristic(let address):
            if failing.contains(address.characteristic) { throw Unreachable() }
            return answers[address.characteristic]
        case .matterAttribute(let address):
            if failing.contains("matter") { throw Unreachable() }
            return matter[address.attributeID]
        }
    }
}

private final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [HomeEvent] = []
    @Sendable func append(_ event: HomeEvent) { lock.withLock { stored.append(event) } }
    var items: [EntityStorageItem] {
        lock.withLock { stored }.compactMap { if case .change(let reading) = $0 { reading.item } else { nil } }
    }
}
