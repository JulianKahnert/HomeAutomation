//
//  DeviceDirectoryTests.swift
//  HomeAutomationServer
//

import Foundation
@testable import HAHomeKitModels
@testable import HAModels
@testable import ServerKit
import Testing

/// The seam "inventory in, directory and placements out": an inventory goes into `DirectorySync`, the in-memory
/// directory shows what the server knows afterwards.
struct DeviceDirectoryTests {
    // MARK: Builders

    static let homeKitBase = "-0000-1000-8000-0026BB765291"
    static let motionType = "00000085" + homeKitBase
    static let batteryType = "00000096" + homeKitBase
    static let lightType = "00000043" + homeKitBase
    static let outletType = "00000047" + homeKitBase
    static let infoType = "0000003E" + homeKitBase

    /// `tag` makes the HomeKit identifiers; a changed tag is an adapter that learned every address anew.
    static func service(_ type: String, name: String, endpoint: String? = nil, tag: String) -> HomeKitInventory.Service {
        HomeKitInventory.Service(
            type: type,
            typeDescription: name,
            name: name,
            isPrimary: false,
            characteristics: [HomeKitInventory.Characteristic(type: "C",
            typeDescription: "c",
            isReadable: true,
            isNotifiable: false,
                                                              isWritable: false,
                                                              mappedType: .motionSensor,
                                                              uniqueIdentifier: "C-\(tag)-\(name)")],
            matterEndpointID: endpoint,
            uniqueIdentifier: "S-\(tag)-\(name)"
        )
    }

    static func eveMotion(name: String = "Eve Motion", serial: String? = "SN-MOTION", node: String? = "111", tag: String = "1") -> HomeKitInventory.Accessory {
        HomeKitInventory.Accessory(
            name: name,
            manufacturer: "Eve",
            model: "Motion",
            category: "Sensor",
            isReachable: true,
            services: [
                service(infoType, name: "Info", tag: tag),
                service(motionType, name: "Motion", endpoint: "1", tag: tag),
                service(batteryType, name: "Battery", endpoint: "2", tag: tag)
            ],
            serialNumber: serial,
            matterNodeID: node,
            uniqueIdentifier: "A-\(tag)-\(name)"
        )
    }

    static func inventory(_ rooms: [(String, [HomeKitInventory.Accessory])], home: String = "Zuhause") -> HomeKitInventory {
        HomeKitInventory(homes: [
            HomeKitInventory.Home(
                name: home,
                rooms: rooms.map { HomeKitInventory.Room(name: $0.0, accessories: $0.1, uniqueIdentifier: "R-\($0.0)") },
                zones: [HomeKitInventory.Zone(name: "EG", uniqueIdentifier: "Z-eg", roomIdentifiers: rooms.map { "R-\($0.0)" })],
                uniqueIdentifier: "H-1"
            )
        ])
    }

    let store = InMemoryDeviceDirectory()
    let day1 = Date(timeIntervalSince1970: 1_800_000_000)
    var day2: Date { day1.addingTimeInterval(86400) }
    var day3: Date { day2.addingTimeInterval(86400) }

    func sync(_ inventory: HomeKitInventory, at date: Date) async throws {
        try await DirectorySync(store: store).sync(inventory, at: date)
    }

    @Test("Two syncs at once never open two placements for one move")
    func parallelSyncsOpenOnePlacement() async throws {
        try await sync(Self.inventory([("Flur", [Self.eveMotion()]), ("Bad", [])]), at: day1)
        let moved = Self.inventory([("Flur", []), ("Bad", [Self.eveMotion()])])
        await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<8 { group.addTask { try await DirectorySync(store: store).sync(moved, at: day2) } }
        }
        let device = try #require(await store.devices().first)
        let open = await store.placements(of: device.id).filter { $0.until == nil }
        #expect(open.count == 1)
    }

    // MARK: First sight

    @Test("The first inventory builds home, zone, rooms, device, functions and the first placement")
    func firstInventory() async throws {
        try await sync(Self.inventory([("Flur", [Self.eveMotion()]), ("Bad", [])]), at: day1)

        let snapshot = try await store.snapshot()
        #expect(snapshot.homes.map(\.name) == ["Zuhause"])
        #expect(Set(snapshot.rooms.map(\.name)) == ["Flur", "Bad"])
        #expect(snapshot.zones.map(\.name) == ["EG"])
        #expect(snapshot.zones.first?.roomIDs.count == 2)
        let device = try #require(snapshot.devices.first)
        #expect(snapshot.devices.count == 1)
        #expect(device.name == "Eve Motion")
        // The accessory information is no function; motion and battery are.
        let kinds = await store.functions(of: device.id).map(\.kind)
        #expect(Set(kinds) == [.motionSensor, .battery])
        let placements = await store.placements(of: device.id)
        #expect(placements.count == 1)
        #expect(placements.first?.from == day1)
        #expect(placements.first?.until == nil)
        #expect(await store.roomName(try #require(placements.first).roomID) == "Flur")
    }

    @Test("Every sync stores all features, not only the one that matched")
    func allFeaturesAreStored() async throws {
        try await sync(Self.inventory([("Flur", [Self.eveMotion()])]), at: day1)

        let snapshot = try await store.snapshot()
        let device = try #require(snapshot.devices.first)
        let features = try #require(snapshot.features[device.id])
        #expect(features == [
            FeatureName.serialNumber: "SN-MOTION", FeatureName.manufacturer: "Eve", FeatureName.model: "Motion",
            FeatureName.matterNodeID: "111", FeatureName.roomName: "Flur", FeatureName.name: "Eve Motion"
        ])
        let motion = try #require(snapshot.functions.first { $0.kind == .motionSensor })
        #expect(snapshot.features[motion.id]?[FeatureName.matterEndpointID] == "1")
        #expect(snapshot.addresses[device.id]?.contains(DirectoryAddress(level: .accessory, identifier: "A-1-Eve Motion")) == true)
    }

    // MARK: Recognition

    @Test("An inventory in which only every uniqueIdentifier changed yields the same devices and functions")
    func changedIdentifiersKeepDevices() async throws {
        let accessories = [Self.eveMotion(), Self.eveMotion(name: "Eve Motion 2", serial: nil, node: nil)]
        try await sync(Self.inventory([("Flur", accessories)]), at: day1)
        let before = try await store.snapshot()

        let reinstalled = [Self.eveMotion(tag: "2"), Self.eveMotion(name: "Eve Motion 2", serial: nil, node: nil, tag: "2")]
        try await sync(Self.inventory([("Flur", reinstalled)]), at: day2)

        let after = try await store.snapshot()
        #expect(Set(after.devices.map(\.id)) == Set(before.devices.map(\.id)))
        #expect(Set(after.functions.map(\.id)) == Set(before.functions.map(\.id)))
        #expect(after.placements == before.placements)
        // The addresses are the new ones.
        let device = try #require(after.devices.first { $0.name == "Eve Motion" })
        #expect(after.addresses[device.id]?.contains(DirectoryAddress(level: .accessory, identifier: "A-2-Eve Motion")) == true)
    }

    @Test("A renamed device with a serial number stays the same device")
    func renamed() async throws {
        try await sync(Self.inventory([("Flur", [Self.eveMotion()])]), at: day1)
        let id = try #require(try await store.snapshot().devices.first?.id)

        try await sync(Self.inventory([("Flur", [Self.eveMotion(name: "Melder Flur")])]), at: day2)

        let devices = await store.devices()
        #expect(devices.count == 1)
        #expect(devices.first?.id == id)
        #expect(devices.first?.name == "Melder Flur")
    }

    @Test("A moved device stays the same device: its placement ends and a new one begins")
    func moved() async throws {
        try await sync(Self.inventory([("Flur", [Self.eveMotion()]), ("Bad", [])]), at: day1)
        let id = try #require(try await store.snapshot().devices.first?.id)

        try await sync(Self.inventory([("Flur", []), ("Bad", [Self.eveMotion()])]), at: day2)

        #expect(await store.devices().count == 1)
        let placements = await store.placements(of: id)
        #expect(placements.count == 2)
        #expect(placements[0].until == day2)
        #expect(placements[1].from == day2)
        #expect(placements[1].until == nil)
        #expect(await store.roomName(placements[1].roomID) == "Bad")
    }

    @Test("A device that is paired again with a new Matter node stays the same device by its serial number")
    func pairedAgain() async throws {
        try await sync(Self.inventory([("Flur", [Self.eveMotion()])]), at: day1)
        let id = try #require(try await store.snapshot().devices.first?.id)

        try await sync(Self.inventory([("Flur", [Self.eveMotion(node: "999", tag: "2")])]), at: day2)

        #expect(await store.devices().map(\.id) == [id])
        #expect(try await store.snapshot().features[id]?[FeatureName.matterNodeID] == "999")
    }

    @Test("Without a serial number the Matter node recognises a renamed and moved device")
    func recognisedByNode() async throws {
        let first = Self.eveMotion(name: "A", serial: nil, node: "42")
        try await sync(Self.inventory([("Flur", [first]), ("Bad", [])]), at: day1)
        let id = try #require(try await store.snapshot().devices.first?.id)

        let second = Self.eveMotion(name: "B", serial: nil, node: "42", tag: "2")
        try await sync(Self.inventory([("Flur", []), ("Bad", [second])]), at: day2)

        #expect(await store.devices().map(\.id) == [id])
    }

    @Test("A virtual switch is a device like any other, recognised by room, name and model")
    func virtualSwitch() async throws {
        let virtual = HomeKitInventory.Accessory(
            name: "Kamin",
            manufacturer: "Homebridge",
            model: "Dummy",
            category: "Switch",
            isReachable: true,
            services: [Self.service("00000049" + Self.homeKitBase, name: "Kamin", tag: "1")],
            uniqueIdentifier: "A-1")
        try await sync(Self.inventory([("Wohnzimmer", [virtual])]), at: day1)
        let id = try #require(try await store.snapshot().devices.first?.id)

        var again = virtual
        again.uniqueIdentifier = "A-2"
        try await sync(Self.inventory([("Wohnzimmer", [again])]), at: day2)

        #expect(await store.devices().map(\.id) == [id])
    }

    @Test("Two accessories with the same serial number, manufacturer and model are one device with the functions of both")
    func doorbell() async throws {
        func part(_ name: String, tag: String = "1") -> HomeKitInventory.Accessory {
            HomeKitInventory.Accessory(
                name: name,
                manufacturer: "Ring",
                model: "Doorbell",
                category: "Video Doorbell",
                isReachable: true,
                services: [Self.service("00000110" + Self.homeKitBase, name: name, tag: tag)],
                serialNumber: "SN-BELL",
                uniqueIdentifier: "A-\(tag)-\(name)")
        }
        try await sync(Self.inventory([("Eingang", [part("Klingel"), part("Kamera")])]), at: day1)

        let devices = await store.devices()
        #expect(devices.count == 1)
        let functions = await store.functions(of: try #require(devices.first).id)
        #expect(Set(functions.map(\.name)) == ["Klingel", "Kamera"])

        // Seen again after a reinstall, in the other order: still one device, the same functions.
        let ids = Set(functions.map(\.id))
        try await sync(Self.inventory([("Eingang", [part("Kamera", tag: "2"), part("Klingel", tag: "2")])]), at: day2)
        #expect(await store.devices().count == 1)
        #expect(Set(await store.functions(of: try #require(devices.first).id).map(\.id)) == ids)
    }

    @Test("Without exactly one hit on the strongest feature a new device begins, and the old one stays")
    func ambiguousBecomesNew() async throws {
        let twin1 = Self.eveMotion(name: "Melder", serial: nil, node: nil, tag: "1")
        var twin2 = twin1
        twin2.uniqueIdentifier = "A-other"
        try await sync(Self.inventory([("Flur", [twin1])]), at: day1)
        try await sync(Self.inventory([("Flur", [twin1, twin2])]), at: day2)
        #expect(await store.devices().count == 2)

        // Both twins are stored with the same room, name and model: a third sight without addresses cannot pick one.
        var stranger = twin1
        stranger.uniqueIdentifier = "A-new"
        stranger.services = []
        try await sync(Self.inventory([("Flur", [stranger])]), at: day3)
        #expect(await store.devices().count == 3)
    }

    @Test("A device that is not seen any more stays in the directory with its placements")
    func notSeenStays() async throws {
        try await sync(Self.inventory([("Flur", [Self.eveMotion()])]), at: day1)
        try await sync(Self.inventory([("Flur", [])]), at: day2)

        let device = try #require(await store.devices().first)
        #expect(device.lastSeen == day1)
        #expect(await store.placements(of: device.id).count == 1)
    }

    @Test("A function of a device is recognised by its Matter endpoint, else by kind, and by name only among equal kinds")
    func functionRecognition() async throws {
        func strip(endpoints: Bool, tag: String) -> HomeKitInventory.Accessory {
            HomeKitInventory.Accessory(
                name: "Leiste",
                manufacturer: "Meross",
                model: "Strip",
                category: "Outlet",
                isReachable: true,
                services: [Self.service(Self.outletType, name: "Dose 1", endpoint: endpoints ? "1" : nil, tag: tag),
                           Self.service(Self.outletType, name: "Dose 2", endpoint: endpoints ? "2" : nil, tag: tag),
                           Self.service(Self.batteryType, name: "Batterie", tag: tag)],
                serialNumber: "SN-STRIP",
                uniqueIdentifier: "A-\(tag)")
        }
        try await sync(Self.inventory([("Büro", [strip(endpoints: false, tag: "1")])]), at: day1)
        let before = try await store.snapshot()
        #expect(before.functions.count == 3)

        // Names are the key among the two outlets, the battery is alone of its kind.
        try await sync(Self.inventory([("Büro", [strip(endpoints: false, tag: "2")])]), at: day2)
        #expect(Set(try await store.snapshot().functions.map(\.id)) == Set(before.functions.map(\.id)))

        // The adapter now delivers endpoints: they join the stored functions instead of making new ones.
        try await sync(Self.inventory([("Büro", [strip(endpoints: true, tag: "3")])]), at: day3)
        let after = try await store.snapshot()
        #expect(Set(after.functions.map(\.id)) == Set(before.functions.map(\.id)))
        let dose2 = try #require(after.functions.first { $0.name == "Dose 2" })
        #expect(after.features[dose2.id]?[FeatureName.matterEndpointID] == "2")
    }

    // MARK: Rooms and homes

    @Test("A room is recognised by its name within the home; the same name in another home is another room")
    func roomsByName() async throws {
        try await sync(Self.inventory([("Flur", [])]), at: day1)
        try await sync(Self.inventory([("Flur", [])]), at: day2)
        try await sync(Self.inventory([("Flur", [])], home: "Ferienhaus"), at: day3)

        let snapshot = try await store.snapshot()
        #expect(snapshot.homes.count == 2)
        #expect(snapshot.rooms.count == 2)
        #expect(Set(snapshot.rooms.map(\.homeID)).count == 2)
    }

    @Test("An unchanged inventory changes nothing but the time it was seen")
    func steadyState() async throws {
        let inventory = Self.inventory([("Flur", [Self.eveMotion()])])
        try await sync(inventory, at: day1)
        let store = try await self.store.snapshot()
        var expected = store
        expected.devices[0].lastSeen = day2
        expected.functions = expected.functions.map { var function = $0; function.lastSeen = day2; return function }

        try await sync(inventory, at: day2)

        #expect(try await self.store.snapshot() == expected)
    }

    @Test("Placements are never overwritten: applying a change that only ends a placement does not move its start")
    func placementsOnlyEnd() {
        var snapshot = DirectorySnapshot()
        let placement = DirectoryPlacement(id: UUID(), deviceID: UUID(), roomID: UUID(), from: day1, until: nil)
        snapshot.apply(DirectoryChanges(openedPlacements: [placement]))
        var moved = placement
        moved.from = day3
        snapshot.apply(DirectoryChanges(openedPlacements: [moved], endedPlacements: [placement.id: day2]))
        snapshot.apply(DirectoryChanges(endedPlacements: [placement.id: day3]))

        #expect(snapshot.placements == [DirectoryPlacement(id: placement.id, deviceID: placement.deviceID, roomID: placement.roomID, from: day1, until: day2)])
    }
}
