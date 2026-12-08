//
//  InventoryFromTableTests.swift
//  HomeAutomationServer
//

import Foundation
@testable import HAHomeKitModels
@testable import HAModels
@testable import ServerKit
import Testing

@Suite("import-inventory --from-table: the inventory comes back from the rows of the old table")
struct InventoryFromTableTests {
    private let syncedAt = Date(timeIntervalSince1970: 1_800_000_000)

    /// What the old server wrote: the rows of an inventory without any feature of recognition.
    private static func oldInventory() -> HomeKitInventory {
        HomekitInventoryTests.inventory([
            ("Bad", accessory("Fenster", serial: nil)),
            ("Bad", accessory("Kamera", serial: nil)),
            ("Küche", accessory("Lampe", serial: nil))
        ])
    }

    private static func accessory(_ name: String, serial: String?) -> HomeKitInventory.Accessory {
        var accessory = HomekitInventoryTests.accessory(name, characteristics: [
            HomekitInventoryTests.characteristic(),
            HomeKitInventory.Characteristic(type: "0000002F-0000-1000-8000-0026BB765291",
            typeDescription: "Battery",
            isReadable: true,
                                            isNotifiable: true,
                                            isWritable: false,
                                            mappedType: nil)
        ])
        accessory.serialNumber = serial
        return accessory
    }

    private func items(_ inventory: HomeKitInventory) -> [HomekitInventoryDbItem] {
        inventory.rows.map { HomekitInventoryDbItem($0, syncedAt: syncedAt) }
    }

    @Test("The rows build the same inventory as the one they were written from")
    func roundTrip() throws {
        let inventory = Self.oldInventory()

        let rebuilt = InventoryFromTable.inventory(from: items(inventory))

        #expect(try rebuilt.comparableJSON() == inventory.comparableJSON())
    }

    @Test("A later handshake with serial numbers recognises the same devices (no duplicate)")
    func laterHandshakeRecognises() async throws {
        let directory = InMemoryDeviceDirectory()
        let old = InventoryFromTable.inventory(from: items(Self.oldInventory()))
        try await DirectorySync(store: directory).sync(old, at: syncedAt)
        let before = try await directory.snapshot()

        // The new adapter sends the same house with serial numbers and identifiers.
        var current = Self.oldInventory()
        for homeIndex in current.homes.indices {
            for roomIndex in current.homes[homeIndex].rooms.indices {
                for accessoryIndex in current.homes[homeIndex].rooms[roomIndex].accessories.indices {
                    current.homes[homeIndex].rooms[roomIndex].accessories[accessoryIndex].serialNumber = "SN-\(current.homes[homeIndex].rooms[roomIndex].accessories[accessoryIndex].name)"
                    current.homes[homeIndex].rooms[roomIndex].accessories[accessoryIndex].uniqueIdentifier = "A-\(current.homes[homeIndex].rooms[roomIndex].accessories[accessoryIndex].name)"
                }
            }
        }
        try await DirectorySync(store: directory).sync(current, at: syncedAt.addingTimeInterval(86400))

        let after = try await directory.snapshot()
        #expect(before.devices.count == 3)
        #expect(Set(after.devices.map(\.id)) == Set(before.devices.map(\.id)))
        #expect(after.placements.filter { $0.until == nil }.count == 3)
    }
}
