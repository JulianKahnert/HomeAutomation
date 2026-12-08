//
//  InventoryImportTests.swift
//  HomeAutomationServer
//

import Foundation
@testable import HAHomeKitModels
@testable import HAModels
import Logging
@testable import ServerKit
import Testing

@Suite("import-inventory: a dumped inventory is stored like a handshake")
struct InventoryImportTests {
    private let inventory = HomekitInventoryTests.sample
    private let syncedAt = Date(timeIntervalSince1970: 1_800_000_000)

    private func temporaryFile() -> String {
        FileManager.default.temporaryDirectory.appendingPathComponent("inventory-\(UUID().uuidString).json").path
    }

    private final class Box: @unchecked Sendable {
        var stored: [(HomeKitInventory, Date)] = []
    }

    @Test("The dump file loads back into the same inventory (the values are not part of the dump)")
    func dumpRoundTrip() throws {
        let path = temporaryFile()
        defer { try? FileManager.default.removeItem(atPath: path) }
        try InventoryDump.write(inventory, to: path)

        let loaded = try InventoryImportCommand.load(path)

        #expect(try loaded.comparableJSON() == inventory.comparableJSON())
    }

    @Test("The import stores the inventory and builds the directory, the same path as the handshake")
    func storesAndSyncsDirectory() async throws {
        let box = Box()
        let directory = InMemoryDeviceDirectory()
        let storage = InventoryStorage(replace: { box.stored.append(($0, $1)) }, directory: directory, dumpPath: nil, logger: Logger(label: "test"))

        try await storage.store(inventory, at: syncedAt)

        #expect(box.stored.count == 1)
        #expect(box.stored.first?.1 == syncedAt)
        #expect(await directory.devices().count == inventory.homes.flatMap(\.rooms).flatMap(\.accessories).count)
    }

    @Test("A file that is not an inventory fails with an error and stores nothing")
    func rejectsGarbage() throws {
        let path = temporaryFile()
        defer { try? FileManager.default.removeItem(atPath: path) }
        try Data("nope".utf8).write(to: URL(fileURLWithPath: path))

        #expect(throws: (any Error).self) { try InventoryImportCommand.load(path) }
    }
}
