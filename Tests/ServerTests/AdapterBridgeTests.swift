//
//  AdapterBridgeTests.swift
//  HomeAutomationServer
//

import Foundation
import HAApplicationLayer
import HAHomeKitModels
@testable import HAModels
@testable import ServerKit
import Testing

/// The seam "raw report in, stored measurement and command out" (spec 001, test seam 1), without HomeKit: the raw
/// reports are recorded ones, as JSON the way the adapter sends them.
struct AdapterBridgeTests {
    // MARK: recorded fixtures

    private static let motionAccessory = "A-MOTION", motionService = "S-MOTION", motionCharacteristic = "C-MOTION"

    /// An Eve Motion (motion, light, battery), a colour lamp, an Eve Thermo (HeaterCooler) and a switch.
    static let inventory = HomeKitInventory(homes: [.init(name: "Home",
                                                          rooms: [
        .init(name: "Office",
              accessories: [
            .init(name: "Eve Motion",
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
                                              uniqueIdentifier: "C-MOTION")],
                      uniqueIdentifier: "S-MOTION"),
                .init(type: "00000084-0000-1000-8000-0026BB765291",
                typeDescription: "Light Sensor",
                name: "Light",
                isPrimary: false,
                      characteristics: [.init(type: "0000006B-0000-1000-8000-0026BB765291",
                      typeDescription: "Light Level",
                                              isReadable: true,
                                              isNotifiable: true,
                                              isWritable: false,
                                              uniqueIdentifier: "C-LUX")],
                      uniqueIdentifier: "S-LUX"),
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
                      uniqueIdentifier: "S-BAT")
                  ], uniqueIdentifier: "A-MOTION"),
            .init(name: "Lamp",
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
                          uniqueIdentifier: "C-POWER",
                          format: "bool"),
                    .init(type: "00000008-0000-1000-8000-0026BB765291",
                    typeDescription: "Brightness",
                    isReadable: true,
                    isNotifiable: true,
                          isWritable: true,
                          uniqueIdentifier: "C-BRIGHT",
                          minimumValue: 0,
                          maximumValue: 100),
                    .init(type: "00000013-0000-1000-8000-0026BB765291",
                    typeDescription: "Hue",
                    isReadable: true,
                    isNotifiable: true,
                          isWritable: true,
                          uniqueIdentifier: "C-HUE"),
                    .init(type: "0000002F-0000-1000-8000-0026BB765291",
                    typeDescription: "Saturation",
                    isReadable: true,
                    isNotifiable: true,
                          isWritable: true,
                          uniqueIdentifier: "C-SAT"),
                    .init(type: "000000CE-0000-1000-8000-0026BB765291",
                    typeDescription: "Color Temperature",
                    isReadable: true,
                    isNotifiable: true,
                          isWritable: true,
                          uniqueIdentifier: "C-CT",
                          minimumValue: 153,
                          maximumValue: 500)
                      ], uniqueIdentifier: "S-LAMP")
            ], uniqueIdentifier: "A-LAMP"),
            .init(name: "Eve Thermo",
            category: "Thermostat",
            isReachable: true,
            services: [
                .init(type: "000000BC-0000-1000-8000-0026BB765291",
                      typeDescription: "Heater Cooler",
                      name: "Thermo",
                      isPrimary: true,
                      characteristics: [
                    .init(type: "00000012-0000-1000-8000-0026BB765291",
                          typeDescription: "Heating Threshold",
                          isReadable: true,
                          isNotifiable: true,
                          isWritable: true,
                          uniqueIdentifier: "C-TARGET",
                          minimumValue: 5,
                          maximumValue: 30),
                    .init(type: "000000B2-0000-1000-8000-0026BB765291",
                    typeDescription: "Target State",
                    isReadable: true,
                    isNotifiable: true,
                          isWritable: true,
                          uniqueIdentifier: "C-MODE"),
                    .init(type: "E863F12E-079E-48FF-8F27-9C2605A29F52",
                    typeDescription: "Custom",
                    isReadable: true,
                    isNotifiable: true,
                          isWritable: false,
                          uniqueIdentifier: "C-VALVE")
                      ], uniqueIdentifier: "S-THERMO")
            ], uniqueIdentifier: "A-THERMO")
              ], uniqueIdentifier: "R-OFFICE")
                                                          ], uniqueIdentifier: "H-HOME")])

    private static func report(_ json: String) throws -> RawReport {
        try JSONDecoder().decode(RawReport.self, from: Data(json.utf8))
    }

    private static func raw(accessory: String, service: String, characteristic: String, type: String, value: String) throws -> RawReport {
        try report(#"{"address":{"accessory":"\#(accessory)","service":"\#(service)","characteristic":"\#(characteristic)"},"type":"\#(type)","value":\#(value),"timestamp":1000}"#)
    }

    /// The directory the server builds from an inventory: devices, functions and placements with ids of their own.
    static func syncedDirectory(of inventory: HomeKitInventory = inventory,
                                in store: InMemoryDeviceDirectory = InMemoryDeviceDirectory(),
                                at date: Date = Date(timeIntervalSince1970: 1_800_000_000)) async throws -> DirectorySnapshot {
        try await DirectorySync(store: store).sync(inventory, at: date)
        return try await store.snapshot()
    }

    /// Hands the bridge the inventory and the directory built from it, as the server does after a sync.
    static func connect(_ bridge: AdapterBridge, inventory: HomeKitInventory = inventory) async throws {
        await bridge.update(inventory: inventory)
        await bridge.apply(directory: try await syncedDirectory(of: inventory))
    }

    /// The key of the property of a function of a device as the directory has it now.
    static func key(in bridge: AdapterBridge, device: String, function: String?, _ type: CharacteristicsType) async throws -> PropertyKey {
        let entry = await bridge.entries().first { $0.place.device?.name == device && $0.place.function?.name == function && $0.type == type }
        return try #require(entry, "no property \(type.rawValue) of \(device)/\(function ?? "-")").key
    }

    private func bridge(rules: HomeKitRules = .standard) async throws -> AdapterBridge {
        let bridge = AdapterBridge(rules: rules, emit: { _ in })
        try await Self.connect(bridge)
        return bridge
    }

    private func key(_ bridge: AdapterBridge, _ device: String, _ function: String?, _ type: CharacteristicsType) async throws -> PropertyKey {
        try await Self.key(in: bridge, device: device, function: function, type)
    }

    private let office = "Office"

    // MARK: reports

    @Test func aMotionReportIsAStoredMotionValueOfTheRoomsAccessory() async throws {
        let bridge = try await bridge()
        let report = try Self.raw(accessory: "A-MOTION",
                                  service: "S-MOTION",
                                  characteristic: "C-MOTION",
                                  type: "00000022-0000-1000-8000-0026BB765291",
                                  value: #"{"bool":{"_0":true}}"#)

        let items = await bridge.items(for: report)

        let item = try #require(items.first)
        #expect(items.count == 1)
        #expect(item.key == (try await key(bridge, "Eve Motion", "Motion", .motionSensor)))
        #expect(item.value == .bool(true))
        #expect(item.origin == .homekit)
    }

    @Test func theDeadlineOfAFunctionStandsWhereItsFunctionStands() async throws {
        let bridge = try await bridge()
        let motion = try await key(bridge, "Eve Motion", "Motion", .motionSensor)
        let deadline = PropertyKey(owner: motion.owner, type: .deadline)

        let place = await bridge.place(of: deadline)

        #expect(place != nil)
        #expect(place == (await bridge.place(of: motion)))
    }

    @Test func aBatteryReportIsANumber() async throws {
        let bridge = try await bridge()
        let report = try Self.raw(accessory: "A-MOTION",
                                  service: "S-BAT",
                                  characteristic: "C-BAT",
                                  type: "00000068-0000-1000-8000-0026BB765291",
                                  value: #"{"int":{"_0":87}}"#)
        let items = await bridge.items(for: report)
        #expect(items.first?.value == .number(87))
        #expect(items.first?.key.type == .batterySensor)
    }

    @Test func aTypeOnTheWrongServiceIsNoProperty() async throws {
        // a battery level of the lamp's service would not be a battery sensor
        let rules = HomeKitRules.standard
        #expect(rules.type(characteristic: "00000068-0000-1000-8000-0026BB765291", serviceType: "00000043-0000-1000-8000-0026BB765291", isBoolFormat: false) == nil)
    }

    @Test func aReportOutsideTheInventoryMakesNothing() async throws {
        let bridge = try await bridge()
        let unknown = try Self.raw(accessory: "A-X", service: "S-X", characteristic: "C-X", type: "00000022-0000-1000-8000-0026BB765291", value: #"{"bool":{"_0":true}}"#)
        #expect(await bridge.items(for: unknown).isEmpty)
    }

    @Test func aValueThatDoesNotFitIsStoredAsAliveWithoutValue() async throws {
        let bridge = try await bridge()
        let report = try Self.raw(accessory: "A-MOTION",
                                  service: "S-BAT",
                                  characteristic: "C-BAT",
                                  type: "00000068-0000-1000-8000-0026BB765291",
                                  value: #"{"string":{"_0":"oops"}}"#)
        let items = await bridge.items(for: report)
        #expect(items.count == 1)
        #expect(items.first?.value == nil)
    }

    // MARK: colour from three raw reports

    @Test func aColourIsJoinedFromHueSaturationAndBrightness() async throws {
        let bridge = try await bridge()
        let lamp = ("A-LAMP", "S-LAMP")
        _ = await bridge.items(for: try Self.raw(accessory: lamp.0, service: lamp.1, characteristic: "C-SAT", type: "0000002F-0000-1000-8000-0026BB765291", value: #"{"double":{"_0":100}}"#))
        _ = await bridge.items(for: try Self.raw(accessory: lamp.0, service: lamp.1, characteristic: "C-BRIGHT", type: "00000008-0000-1000-8000-0026BB765291", value: #"{"int":{"_0":100}}"#))

        let items = await bridge.items(for: try Self.raw(accessory: lamp.0, service: lamp.1, characteristic: "C-HUE", type: "00000013-0000-1000-8000-0026BB765291", value: #"{"double":{"_0":0}}"#))

        // hue 0 with full saturation and brightness is red
        #expect(items.count == 1)
        #expect(items.first?.key.type == .color)
        let red = rgb(h: 0, s: 1, v: 1)
        #expect(items.first?.value == .text("\(red.red) \(red.green) \(red.blue)"))
    }

    @Test func aBrightnessReportAlsoMakesTheBrightnessProperty() async throws {
        let bridge = try await bridge()
        let items = await bridge.items(for: try Self.raw(accessory: "A-LAMP", service: "S-LAMP", characteristic: "C-BRIGHT", type: "00000008-0000-1000-8000-0026BB765291", value: #"{"int":{"_0":40}}"#))
        #expect(items.map(\.key.type) == [.brightness])
        #expect(items.first?.value == .number(40))
    }

    @Test func theColourTemperatureIsInvertedOverTheMetadataRange() async throws {
        let bridge = try await bridge()
        let items = await bridge.items(for: try Self.raw(accessory: "A-LAMP", service: "S-LAMP", characteristic: "C-CT", type: "000000CE-0000-1000-8000-0026BB765291", value: #"{"int":{"_0":153}}"#))
        #expect(items.first?.value == .number(1))
    }

    // MARK: Eve and heating

    @Test func theEveValveReportOnACustomTypeIsTheValvePosition() async throws {
        let bridge = try await bridge()
        let items = await bridge.items(for: try Self.raw(accessory: "A-THERMO", service: "S-THERMO", characteristic: "C-VALVE", type: "E863F12E-079E-48FF-8F27-9C2605A29F52", value: #"{"int":{"_0":35}}"#))
        #expect(items.first?.key.type == .valvePosition)
        #expect(items.first?.value == .number(35))
    }

    @Test func aHeaterCoolerModeIsRenumbered() async throws {
        let bridge = try await bridge()
        // TargetHeaterCoolerState 1 is heat, which is 1 in HeatingMode
        let heat = await bridge.items(for: try Self.raw(accessory: "A-THERMO", service: "S-THERMO", characteristic: "C-MODE", type: "000000B2-0000-1000-8000-0026BB765291", value: #"{"int":{"_0":1}}"#))
        #expect(heat.first?.value == .number(Double(HeatingMode.heat.rawValue)))
        // 0 is auto there and 3 in HeatingMode
        let auto = await bridge.items(for: try Self.raw(accessory: "A-THERMO", service: "S-THERMO", characteristic: "C-MODE", type: "000000B2-0000-1000-8000-0026BB765291", value: #"{"int":{"_0":0}}"#))
        #expect(auto.first?.value == .number(Double(HeatingMode.auto.rawValue)))
    }

    @Test func theMatterValveAttributesAreInterpreted() {
        #expect(RawValueMapping.valvePercent(fromMatter: .int(60)) == 60)
        #expect(RawValueMapping.valvePercent(fromMatter: .int(101)) == nil)
        #expect(RawValueMapping.calibrationInC(fromMatter: .int(-5)) == -0.5)
        #expect(RawValueMapping.calibrationInC(fromMatter: .int(-128)) == nil)
    }

    // MARK: commands

    @Test func aCommandIsResolvedToTheCharacteristicsAddress() async throws {
        let bridge = try await bridge()
        let power = try await key(bridge, "Lamp", "Lamp", .switcher)
        #expect(try await bridge.command(for: .turnOn(power)) == .writes([RawWrite(characteristic: "C-POWER", value: .bool(true))]))
        #expect(try await bridge.command(for: .turnOff(power)) == .writes([RawWrite(characteristic: "C-POWER", value: .bool(false))]))
    }

    @Test func brightnessAndColourTemperatureUseTheMetadataRange() async throws {
        let bridge = try await bridge()
        let brightness = try await key(bridge, "Lamp", "Lamp", .brightness)
        #expect(try await bridge.command(for: .setBrightness(brightness, 0.5)) == .writes([RawWrite(characteristic: "C-BRIGHT", value: .int(50))]))
        let temperature = try await key(bridge, "Lamp", "Lamp", .colorTemperature)
        // 0 is warm, which is the highest mired value
        #expect(try await bridge.command(for: .setColorTemperature(temperature, 0)) == .writes([RawWrite(characteristic: "C-CT", value: .int(500))]))
    }

    @Test func aTargetTemperatureIsClampedToTheMetadata() async throws {
        let bridge = try await bridge()
        let target = try await key(bridge, "Eve Thermo", "Thermo", .targetTemperature)
        #expect(try await bridge.command(for: .setTargetTemperature(target, celsius: 99)) == .writes([RawWrite(characteristic: "C-TARGET", value: .double(30))]))
    }

    @Test func aColourWritesTheSaturationBeforeTheHue() async throws {
        let bridge = try await bridge()
        let color = try await key(bridge, "Lamp", "Lamp", .color)
        let command = try await bridge.command(for: .setRGB(color, rgb: RGB(red: 1, green: 0, blue: 0)))
        guard case .writes(let writes) = command else { Issue.record("no writes"); return }
        #expect(writes.map(\.characteristic) == ["C-SAT", "C-HUE"])
    }

    @Test func aCommandForAnUnknownPropertyThrows() async throws {
        let bridge = try await bridge()
        let missing = PropertyKey(function: FunctionID(UUID()), type: .switcher)
        await #expect(throws: AdapterBridgeError.noCharacteristic(missing)) { try await bridge.command(for: .turnOn(missing)) }
    }

    @Test func theDirectoryAnswersWhereAPropertyStandsAndWhichFunctionItIs() async throws {
        let store = InMemoryDeviceDirectory()
        try await DirectorySync(store: store).sync(Self.inventory, at: Date(timeIntervalSince1970: 1_800_000_000))
        var snapshot = try await store.snapshot()

        let fromInventory = AdapterBridge.entries(in: Self.inventory, rules: .standard)
        #expect(fromInventory.isEmpty, "without a directory there is no function a value could hang on")

        // The directory moves the motion sensor to another room: the entry follows the open placement, not the inventory's room.
        let device = try #require(snapshot.devices.first { $0.name == "Eve Motion" })
        let kitchen = DirectoryRoom(id: UUID(), homeID: device.homeID, name: "Kitchen")
        snapshot.rooms.append(kitchen)
        snapshot.placements = snapshot.placements.map { placement in
            var moved = placement
            if placement.deviceID == device.id { moved.roomID = kitchen.id }
            return moved
        }
        let entries = AdapterBridge.entries(in: Self.inventory, rules: .standard, directory: snapshot)
        let motion = try #require(entries.first { $0.type == .motionSensor })
        #expect(motion.place.room == "Kitchen")
        #expect(motion.place.device == "Eve Motion")
        #expect(motion.deviceID == DeviceID(device.id))
        #expect(motion.key.function != nil)
        // A query of the old room no longer finds it.
        let oldRoom = FunctionQuery(home: "Home", room: "Office", kind: .motionSensor)
        #expect(!entries.contains { oldRoom.matches(place: $0.place, type: $0.type) })
        #expect(entries.contains { FunctionQuery(home: "Home", room: "Kitchen", kind: .motionSensor).matches(place: $0.place, type: $0.type) })
    }

    @Test func aCommandWithoutAnAdapterFailsInsteadOfReportingSuccess() async throws {
        let bridge = AdapterBridge(emit: { _ in })
        try await Self.connect(bridge)
        let power = try await key(bridge, "Lamp", "Lamp", .switcher)
        await #expect(throws: AdapterBridgeError.noAdapter) {
            try await bridge.perform(.turnOn(power))
        }
    }

    @Test func performSendsTheRawWriteToTheAdapter() async throws {
        let adapter = RecordingAdapter()
        let bridge = AdapterBridge(adapter: adapter, emit: { _ in })
        try await Self.connect(bridge)
        try await bridge.perform(.turnOn(try await key(bridge, "Lamp", "Lamp", .switcher)))
        #expect(await adapter.writes == [RawWrite(characteristic: "C-POWER", value: .bool(true))])
    }

    // MARK: the subscription list and the new-type case

    @Test func theSubscriptionListFollowsTheRulesAndIncludesTheColourSiblings() async throws {
        let list = try await bridge().subscriptions.types
        #expect(list.contains(HomeKitCharacteristicType.currentTemperature.rawValue))
        #expect(list.contains(HomeKitCharacteristicType.saturation.rawValue))
        #expect(list.contains(HomeKitVendorCharacteristicType.eveValvePosition.rawValue))
        #expect(!list.contains(HomeKitCharacteristicType.batteryLevel.rawValue), "the battery is read on request, not subscribed")
    }

    /// Mandatory case: a type the server maps newly becomes a property after a server deploy alone, with the adapter unchanged.
    @Test func aNewlyMappedTypeBecomesAPropertyWithTheAdapterUnchanged() async throws {
        let hue = HomeKitCharacteristicType.currentLightLevel
        // the adapter: passes on everything it receives, subscribes to what the server last told it
        let adapter = FakeAdapter(devices: [hue.rawValue: (accessory: "A-MOTION", service: "S-LUX", characteristic: "C-LUX")])

        // deploy 1: the server does not map the type yet
        let before = LockedEvents()
        let oldServer = AdapterBridge(rules: .standard.removing(hue), adapter: adapter, emit: before.append)
        try await Self.connect(oldServer)
        await adapter.deliver(value: .double(120)) { await oldServer.receive($0) }
        #expect(before.events.isEmpty)
        let oldList = await adapter.subscribed
        #expect(!oldList.contains(hue.rawValue))

        // deploy 2: the new server maps it; the same adapter, no new release
        let after = LockedEvents()
        let newServer = AdapterBridge(rules: .standard, adapter: adapter, emit: after.append)
        try await Self.connect(newServer)
        await adapter.deliver(value: .double(120)) { await newServer.receive($0) }

        let subscribed = await adapter.subscribed
        #expect(subscribed.contains(hue.rawValue))
        guard case .change(let item)? = after.events.first else { Issue.record("no change event"); return }
        #expect(item.key == (try await key(newServer, "Eve Motion", "Light", .lightSensor)))
        #expect(item.value == .number(120))
    }

    // MARK: through storage

    @Test func aRawReportEndsAsAStoredMeasurement() async throws {
        let storage = MemoryStorage()
        let manager = await HomeManager(getAdapter: { nil },
                                        storageRepo: storage,
                                        notificationSender: SilentSender(),
                                        location: Location(latitude: 52.52, longitude: 13.405),
                                        onReportedChange: { _ in })
        let events = LockedEvents()
        let bridge = AdapterBridge(emit: events.append)
        try await Self.connect(bridge)
        await bridge.receive(try Self.raw(accessory: "A-MOTION",
                                          service: "S-MOTION",
                                          characteristic: "C-MOTION",
                                          type: "00000022-0000-1000-8000-0026BB765291",
                                          value: #"{"bool":{"_0":true}}"#))
        for case .change(let reading) in events.events { await manager.addEntityHistory(reading.item) }
        await storage.waitForChanges(1)

        let id = try await key(bridge, "Eve Motion", "Motion", .motionSensor)
        let stored = try await storage.getCurrent(id)
        #expect(stored?.value == .bool(true))
    }
}

private actor RecordingAdapter: RawAdapting {
    private(set) var writes: [RawWrite] = []
    private(set) var subscriptions: SubscriptionList?
    func write(_ writes: [RawWrite]) async throws { self.writes += writes }
    func addToScene(_ entry: RawSceneEntry) async throws {}
    func read(_ request: RawReadRequest) async throws -> RawValue? { nil }
    func setSubscriptions(_ list: SubscriptionList) async throws { subscriptions = list }
}

/// An adapter that keeps the last list it was given and reports a value only when its type is subscribed.
private actor FakeAdapter: RawAdapting {
    private(set) var subscribed: [String] = []
    private let devices: [String: (accessory: String, service: String, characteristic: String)]

    init(devices: [String: (accessory: String, service: String, characteristic: String)]) {
        self.devices = devices
    }

    func write(_ writes: [RawWrite]) async throws {}
    func addToScene(_ entry: RawSceneEntry) async throws {}
    func read(_ request: RawReadRequest) async throws -> RawValue? { nil }
    func setSubscriptions(_ list: SubscriptionList) async throws { subscribed = list.types }

    func deliver(value: RawValue, to receive: (RawReport) async -> Void) async {
        for type in subscribed {
            guard let device = devices[type] else { continue }
            await receive(RawReport(address: HomeKitAddress(accessory: device.accessory, service: device.service, characteristic: device.characteristic),
                                    type: type,
                                    value: value))
        }
    }
}

private final class LockedEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [HomeEvent] = []
    var events: [HomeEvent] { lock.withLock { stored } }
    @Sendable func append(_ event: HomeEvent) { lock.withLock { stored.append(event) } }
}

struct AdapterBridgeStoredInventoryTests {
    @Test func aReportBeforeTheFirstSyncIsKnownFromTheStoredInventory() async throws {
        let bridge = AdapterBridge(rules: .standard, emit: { _ in })
        let json = #"{"address":{"accessory":"A-THERMO","service":"S-THERMO","characteristic":"C-VALVE"},"type":"E863F12E-079E-48FF-8F27-9C2605A29F52","value":{"int":{"_0":35}},"timestamp":1000}"#
        let report = try JSONDecoder().decode(RawReport.self, from: Data(json.utf8))
        #expect(await bridge.items(for: report).isEmpty)

        let inventory = AdapterBridgeTests.inventory
        await bridge.loadDirectory(from: inventory, directory: try await AdapterBridgeTests.syncedDirectory(of: inventory))

        #expect(await !bridge.items(for: report).isEmpty)
    }
}
