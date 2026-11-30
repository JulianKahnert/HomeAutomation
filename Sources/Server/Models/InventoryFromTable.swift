//
//  InventoryFromTable.swift
//  HomeAutomationServer
//

import Fluent
import Foundation
import HAHomeKitModels
import HAModels

/// Builds a `HomeKitInventory` back from the rows of the `homekitInventory` table (the inverse of `HomeKitInventory.rows`).
/// Used by `import-inventory --from-table` on a copy of the production database, whose rows were written by the old
/// server: the columns of the features of recognition are `NULL` there, so the inventory carries no serial numbers,
/// node ids or identifiers, only room, name, manufacturer and model.
enum InventoryFromTable {
    /// Rows must be in insertion order (by id): the table keeps no accessory or service id of its own, so a new
    /// accessory or service starts when its columns change. A characteristic type that repeats within a service starts
    /// the next service. Two accessories with the same room, name and model in a row merge into one: recognition by
    /// room, name and model could not tell them apart either (their serial numbers are not in the old rows).
    static func inventory(from rows: [HomekitInventoryDbItem]) -> HomeKitInventory {
        var homes: [HomeKitInventory.Home] = []
        var previous: HomekitInventoryDbItem?
        for row in rows {
            if homes.last?.name != row.homeName || homes.last?.uniqueIdentifier != row.homeIdentifier {
                homes.append(HomeKitInventory.Home(name: row.homeName, rooms: [], uniqueIdentifier: row.homeIdentifier))
            }
            let homeIndex = homes.count - 1
            let roomIndex: Int
            if let existing = homes[homeIndex].rooms.firstIndex(where: { $0.name == row.roomName && $0.uniqueIdentifier == row.roomIdentifier }) {
                roomIndex = existing
            } else {
                homes[homeIndex].rooms.append(HomeKitInventory.Room(name: row.roomName, accessories: [], uniqueIdentifier: row.roomIdentifier))
                roomIndex = homes[homeIndex].rooms.count - 1
            }
            let continuesAccessory = previous.map { sameAccessory($0, row) } ?? false
            let continuesService = continuesAccessory && (previous.map { sameService($0, row) } ?? false)
            let repeatsCharacteristic = continuesService
                && homes[homeIndex].rooms[roomIndex].accessories.last?.services.last?.characteristics.contains { $0.type == row.characteristicType } == true
            let newAccessory = !continuesAccessory || homes[homeIndex].rooms[roomIndex].accessories.isEmpty
            if newAccessory {
                homes[homeIndex].rooms[roomIndex].accessories.append(HomeKitInventory.Accessory(
                    name: row.accessoryName,
                    manufacturer: row.manufacturer,
                    model: row.model,
                    category: row.accessoryCategory,
                    isReachable: row.isReachable,
                    services: [],
                    serialNumber: row.serialNumber,
                    matterNodeID: row.matterNodeID,
                    uniqueIdentifier: row.accessoryIdentifier))
            }
            let accessoryIndex = homes[homeIndex].rooms[roomIndex].accessories.count - 1
            if newAccessory || !continuesService || repeatsCharacteristic {
                homes[homeIndex].rooms[roomIndex].accessories[accessoryIndex].services.append(HomeKitInventory.Service(
                    type: row.serviceType,
                    typeDescription: row.serviceTypeDescription,
                    name: row.serviceName,
                    isPrimary: row.isPrimaryService,
                    characteristics: [],
                    matterEndpointID: row.matterEndpointID,
                    uniqueIdentifier: row.serviceIdentifier))
            }
            let serviceIndex = homes[homeIndex].rooms[roomIndex].accessories[accessoryIndex].services.count - 1
            homes[homeIndex].rooms[roomIndex].accessories[accessoryIndex].services[serviceIndex].characteristics.append(HomeKitInventory.Characteristic(
                type: row.characteristicType,
                typeDescription: row.characteristicDescription,
                isReadable: row.isReadable,
                isNotifiable: row.isNotifiable,
                isWritable: row.isWritable,
                mappedType: row.mappedType.flatMap(CharacteristicsType.init(rawValue:)),
                value: row.value,
                uniqueIdentifier: row.characteristicIdentifier,
                format: row.format,
                units: row.units,
                minimumValue: row.minimumValue,
                maximumValue: row.maximumValue,
                stepValue: row.stepValue))
            previous = row
        }
        return HomeKitInventory(homes: homes)
    }

    private static func sameAccessory(_ left: HomekitInventoryDbItem, _ right: HomekitInventoryDbItem) -> Bool {
        left.homeName == right.homeName && left.roomName == right.roomName && left.accessoryName == right.accessoryName && left.accessoryCategory == right.accessoryCategory
            && left.manufacturer == right.manufacturer && left.model == right.model && left.accessoryIdentifier == right.accessoryIdentifier
    }

    private static func sameService(_ left: HomekitInventoryDbItem, _ right: HomekitInventoryDbItem) -> Bool {
        left.serviceType == right.serviceType && left.serviceName == right.serviceName && left.serviceIdentifier == right.serviceIdentifier
    }

    /// The snapshot in the table and the time it was taken (the newest `syncedAt`); `nil` when the table is empty.
    static func load(from database: any Database) async throws -> (inventory: HomeKitInventory, syncedAt: Date)? {
        let rows = try await HomekitInventoryDbItem.query(on: database).sort(\.$id).all()
        guard let syncedAt = rows.map(\.syncedAt).max() else { return nil }
        return (inventory(from: rows), syncedAt)
    }
}
