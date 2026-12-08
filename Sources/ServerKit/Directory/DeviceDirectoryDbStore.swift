//
//  DeviceDirectoryDbStore.swift
//  HomeAutomationServer
//

import Fluent
import Foundation

/// The device directory in the database. A placement is only inserted or ended (and only while open); no method here
/// deletes a placement, a home, a room, a device or a function. The memberships of a zone, the features and the addresses
/// of an owner are replaced as a whole.
struct DeviceDirectoryDbStore: DeviceDirectoryStore {
    /// Resolved per query, see `EntityStorageDbRepository.database`.
    let database: @Sendable () -> any Database

    func snapshot() async throws -> DirectorySnapshot {
        let database = database()
        var snapshot = DirectorySnapshot()
        snapshot.homes = try await HomeDbItem.query(on: database).all().map { DirectoryHome(id: $0.id ?? UUID(), name: $0.name) }
        snapshot.rooms = try await RoomDbItem.query(on: database).all().map { DirectoryRoom(id: $0.id ?? UUID(), homeID: $0.homeId, name: $0.name) }
        let zoneRooms = Dictionary(grouping: try await ZoneRoomDbItem.query(on: database).all(), by: \.zoneId)
        snapshot.zones = try await ZoneDbItem.query(on: database).all().map { zone in
            let id = zone.id ?? UUID()
            let roomIDs = (zoneRooms[id] ?? []).map(\.roomId).sorted { $0.uuidString < $1.uuidString }
            return DirectoryZone(id: id, homeID: zone.homeId, name: zone.name, roomIDs: roomIDs)
        }
        snapshot.devices = try await DeviceDbItem.query(on: database).all().map {
            DirectoryDevice(id: $0.id ?? UUID(),
                            homeID: $0.homeId,
                            name: $0.name,
                            manufacturer: $0.manufacturer,
                            model: $0.model,
                            category: $0.category,
                            firstSeen: $0.firstSeen,
                            lastSeen: $0.lastSeen)
        }
        snapshot.functions = try await DeviceFunctionDbItem.query(on: database).all().compactMap {
            guard let kind = DeviceFunctionKind(rawValue: $0.kind) else { return nil }
            return DirectoryFunction(id: $0.id ?? UUID(), deviceID: $0.deviceId, kind: kind, name: $0.name, lastSeen: $0.lastSeen)
        }
        snapshot.placements = try await PlacementDbItem.query(on: database).all().map {
            DirectoryPlacement(id: $0.id ?? UUID(), deviceID: $0.deviceId, roomID: $0.roomId, from: $0.startedAt, until: $0.endedAt)
        }
        for feature in try await DirectoryFeatureDbItem.query(on: database).all() {
            snapshot.features[feature.ownerId, default: [:]][feature.name] = feature.value
        }
        for address in try await DirectoryAddressDbItem.query(on: database).all() {
            guard let level = DirectoryAddress.Level(rawValue: address.level) else { continue }
            snapshot.addresses[address.ownerId, default: []]
                .append(DirectoryAddress(level: level, identifier: address.identifier, characteristicType: address.characteristicType))
        }
        snapshot.addresses = snapshot.addresses.mapValues { $0.sorted() }
        return snapshot
    }

    func apply(_ changes: DirectoryChanges) async throws {
        try await database().transaction { database in
            // Referenced records first.
            for home in changes.homes {
                if let item = try await HomeDbItem.find(home.id, on: database) {
                    item.name = home.name
                    try await item.update(on: database)
                } else {
                    try await HomeDbItem(home).create(on: database)
                }
            }
            for room in changes.rooms where try await RoomDbItem.find(room.id, on: database) == nil {
                try await RoomDbItem(room).create(on: database)
            }
            for zone in changes.zones {
                if let item = try await ZoneDbItem.find(zone.id, on: database) {
                    item.name = zone.name
                    try await item.update(on: database)
                } else {
                    try await ZoneDbItem(zone).create(on: database)
                }
                try await ZoneRoomDbItem.query(on: database).filter(\.$zoneId == zone.id).delete()
                for roomID in zone.roomIDs {
                    try await ZoneRoomDbItem(zoneId: zone.id, roomId: roomID).create(on: database)
                }
            }
            for device in changes.devices {
                if let item = try await DeviceDbItem.find(device.id, on: database) {
                    item.update(from: device)
                    try await item.update(on: database)
                } else {
                    try await DeviceDbItem(device).create(on: database)
                }
            }
            for function in changes.functions {
                if let item = try await DeviceFunctionDbItem.find(function.id, on: database) {
                    item.update(from: function)
                    try await item.update(on: database)
                } else {
                    try await DeviceFunctionDbItem(function).create(on: database)
                }
            }
            // Ending first, so a device never has two open placements, not even inside the transaction.
            for (id, until) in changes.endedPlacements {
                try await PlacementDbItem.query(on: database).filter(\.$id == id).filter(\.$endedAt == nil).set(\.$endedAt, to: until).update()
            }
            for placement in changes.openedPlacements where try await PlacementDbItem.find(placement.id, on: database) == nil {
                try await PlacementDbItem(placement).create(on: database)
            }
            for (owner, features) in changes.featureSets {
                try await DirectoryFeatureDbItem.query(on: database).filter(\.$ownerId == owner).delete()
                for (name, value) in features.sorted(by: { $0.key < $1.key }) {
                    try await DirectoryFeatureDbItem(ownerId: owner, name: name, value: value).create(on: database)
                }
            }
            for (owner, addresses) in changes.addressSets {
                try await DirectoryAddressDbItem.query(on: database).filter(\.$ownerId == owner).delete()
                for address in addresses {
                    try await DirectoryAddressDbItem(ownerId: owner, address: address).create(on: database)
                }
            }
        }
    }
}
