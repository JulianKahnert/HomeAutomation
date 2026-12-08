//
//  InventoryDump.swift
//  HomeAutomationServer
//

import Foundation
import HAHomeKitModels
import HAModels

/// Writes the inventory as comparable JSON to a file, for the Matter node id experiment: dump before and after
/// reinstalling the adapter and diff the two files. Active only when `HA_INVENTORY_DUMP_PATH` is set.
enum InventoryDump {
    static let environmentKey = "HA_INVENTORY_DUMP_PATH"

    static func write(_ inventory: HomeKitInventory, to path: String) throws {
        try inventory.comparableJSON().write(toFile: path, atomically: true, encoding: .utf8)
    }
}
