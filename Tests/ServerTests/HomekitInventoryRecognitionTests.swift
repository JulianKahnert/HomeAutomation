//
//  HomekitInventoryRecognitionTests.swift
//  HomeAutomationServer
//

import Foundation
@testable import HAHomeKitModels
@testable import HAModels
@testable import ServerKit
import Testing

/// The features by which a device is recognised again: serial number, Matter ids, HomeKit identifiers and zones.
struct HomekitInventoryRecognitionTests {
    static let characteristic = HomeKitInventory.Characteristic(
        type: "0000006A-0000-1000-8000-0026BB765291",
        typeDescription: "Contact State",
        isReadable: true,
        isNotifiable: true,
        isWritable: false,
        mappedType: .contactSensor,
        value: "0",
        uniqueIdentifier: "C-1"
    )

    static func accessory(serialNumber: String? = "SN-1") -> HomeKitInventory.Accessory {
        HomeKitInventory.Accessory(
            name: "Fenster",
            manufacturer: "Eve",
            model: "Door",
            category: "Sensor",
            isReachable: true,
            services: [HomeKitInventory.Service(type: "80",
            typeDescription: "Contact Sensor",
            name: "Contact",
            isPrimary: true,
                                                characteristics: [characteristic],
                                                matterEndpointID: "2",
                                                uniqueIdentifier: "S-1")],
            serialNumber: serialNumber,
            matterNodeID: "1234567890123456789",
            uniqueIdentifier: "A-1"
        )
    }

    /// "Flur" is in two zones, "Garage" in none.
    static let inventory = HomeKitInventory(homes: [
        HomeKitInventory.Home(
            name: "Home",
            rooms: [
                HomeKitInventory.Room(name: "Flur", accessories: [accessory()], uniqueIdentifier: "R-flur"),
                HomeKitInventory.Room(name: "Garage", accessories: [], uniqueIdentifier: "R-garage")
            ],
            zones: [
                HomeKitInventory.Zone(name: "EG", uniqueIdentifier: "Z-eg", roomIdentifiers: ["R-flur"]),
                HomeKitInventory.Zone(name: "OG", uniqueIdentifier: "Z-og", roomIdentifiers: ["R-flur"])
            ],
            uniqueIdentifier: "H-1"
        )
    ])

    @Test("A row carries the features of every level")
    func rowCarriesFeatures() throws {
        let row = try #require(Self.inventory.rows.first)

        #expect(row.homeIdentifier == "H-1")
        #expect(row.roomIdentifier == "R-flur")
        #expect(row.accessory.serialNumber == "SN-1")
        #expect(row.accessory.matterNodeID == "1234567890123456789")
        #expect(row.accessory.uniqueIdentifier == "A-1")
        #expect(row.service.matterEndpointID == "2")
        #expect(row.service.uniqueIdentifier == "S-1")
        #expect(row.characteristic.uniqueIdentifier == "C-1")
    }

    @Test("An empty serial number is missing, not an empty text")
    func emptySerialIsMissing() {
        #expect(Self.accessory(serialNumber: "").serialNumber == nil)
        #expect(Self.accessory(serialNumber: "  ").serialNumber == nil)
        #expect(Self.accessory(serialNumber: nil).serialNumber == nil)
        #expect(Self.accessory(serialNumber: "SN-1").serialNumber == "SN-1")
    }

    @Test("A room can be in several zones or in none")
    func zonesFlatten() {
        let rows = Self.inventory.zoneRows

        #expect(rows.map(\.zoneName) == ["EG", "OG"])
        #expect(rows.map(\.roomIdentifier) == ["R-flur", "R-flur"])
        #expect(rows.allSatisfy { $0.homeIdentifier == "H-1" })
        #expect(!rows.contains { $0.roomIdentifier == "R-garage" })
    }

    @Test("A zone without rooms is still a row")
    func emptyZoneIsARow() {
        var inventory = Self.inventory
        inventory.homes[0].zones.append(HomeKitInventory.Zone(name: "UG", uniqueIdentifier: "Z-ug", roomIdentifiers: []))

        let empty = inventory.zoneRows.filter { $0.zoneName == "UG" }
        #expect(empty.count == 1)
        #expect(empty.first?.roomIdentifier == nil)
    }

    @Test("The new features survive the wire")
    func roundTrip() throws {
        let data = try JSONEncoder().encode(Self.inventory)
        #expect(try JSONDecoder().decode(HomeKitInventory.self, from: data) == Self.inventory)
    }

    @Test("An inventory of an older adapter, without the new fields, is still read")
    func oldAdapterPayload() throws {
        let json = """
        {"homes":[{"name":"Home","rooms":[{"name":"Bad","accessories":[{"name":"Lampe","category":"Light","isReachable":true,
        "services":[{"type":"43","typeDescription":"Lightbulb","name":"L","isPrimary":true,
        "characteristics":[{"type":"25","typeDescription":"On","isReadable":true,"isNotifiable":true,"isWritable":true}]}]}]}]}]}
        """
        let inventory = try JSONDecoder().decode(HomeKitInventory.self, from: Data(json.utf8))

        let home = try #require(inventory.homes.first)
        #expect(home.zones.isEmpty)
        #expect(home.uniqueIdentifier == nil)
        let accessory = try #require(home.rooms.first?.accessories.first)
        #expect(accessory.serialNumber == nil)
        #expect(accessory.matterNodeID == nil)
        #expect(accessory.services.first?.matterEndpointID == nil)
        #expect(inventory.rows.count == 1)
    }

    @Test("A row of the table stores the features")
    func dbItemStoresFeatures() throws {
        let item = HomekitInventoryDbItem(try #require(Self.inventory.rows.first), syncedAt: Date())

        #expect(item.homeIdentifier == "H-1")
        #expect(item.roomIdentifier == "R-flur")
        #expect(item.accessoryIdentifier == "A-1")
        #expect(item.serialNumber == "SN-1")
        #expect(item.matterNodeID == "1234567890123456789")
        #expect(item.serviceIdentifier == "S-1")
        #expect(item.matterEndpointID == "2")
        #expect(item.characteristicIdentifier == "C-1")
    }

    @Test("A zone row of the table stores zone and room")
    func zoneDbItem() throws {
        let item = HomekitInventoryZoneDbItem(try #require(Self.inventory.zoneRows.first), syncedAt: Date(timeIntervalSince1970: 5))

        #expect(item.homeIdentifier == "H-1")
        #expect(item.zoneIdentifier == "Z-eg")
        #expect(item.zoneName == "EG")
        #expect(item.roomIdentifier == "R-flur")
        #expect(item.syncedAt == Date(timeIntervalSince1970: 5))
    }

    @Test("The comparable JSON is the same for the same inventory, whatever the values are")
    func comparableJSON() throws {
        var other = Self.inventory
        other.homes[0].rooms[0].accessories[0].services[0].characteristics[0].value = "1"

        let first = try Self.inventory.comparableJSON()
        #expect(first == (try other.comparableJSON()))
        #expect(!first.contains("\"value\""))
        #expect(first.contains("\"matterNodeID\" : \"1234567890123456789\""))
        #expect(first.contains("\"serialNumber\" : \"SN-1\""))
    }

    @Test("The dump writes the comparable JSON to the file")
    func dumpWritesFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("inventory-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        try InventoryDump.write(Self.inventory, to: url.path)

        #expect(try String(contentsOf: url, encoding: .utf8) == (try Self.inventory.comparableJSON()))
    }
}
