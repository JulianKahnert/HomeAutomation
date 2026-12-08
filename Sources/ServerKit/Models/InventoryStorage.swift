//
//  InventoryStorage.swift
//  HomeAutomationServer
//

import Foundation
import HAHomeKitModels
import HAModels
import Logging

/// What the server does with an inventory it received: store it, build the device directory from it and, when
/// `HA_INVENTORY_DUMP_PATH` is set, write it as JSON. The adapter handshake and `import-inventory` both go through here.
struct InventoryStorage: Sendable {
    let replace: @Sendable (HomeKitInventory, Date) async throws -> Void
    let directory: any DeviceDirectoryStore
    let dumpPath: String?
    let logger: Logger

    func store(_ inventory: HomeKitInventory, at syncedAt: Date) async throws {
        try await replace(inventory, syncedAt)
        // The directory is built from the same inventory; a failure leaves the inventory stored and the directory as it was.
        do {
            try await DirectorySync(store: directory).sync(inventory, at: syncedAt)
        } catch {
            logger.warning("Device directory not updated", metadata: ["error": "\(error)"])
        }
        if let dumpPath {
            try InventoryDump.write(inventory, to: dumpPath)
        }
    }
}
