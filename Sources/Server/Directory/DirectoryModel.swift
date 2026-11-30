//
//  DirectoryModel.swift
//  HomeAutomationServer
//

import Foundation

/// The kinds of a function: a fixed list in the server; a new kind is a server deploy. The mapping from HomeKit's
/// service types is HomeKit vocabulary and lives in the AdapterBridge (`HomeKitFunctionKinds.swift`).
enum DeviceFunctionKind: String, Sendable, Codable, CaseIterable {
    case motionSensor, contactSensor, lightSensor, temperatureSensor, humiditySensor, airQualitySensor, carbonDioxideSensor
    case light, outlet, switcher, thermostat, valve, lock
    case battery, camera, doorbell, button
    /// A service with mapped characteristics but no kind of its own.
    case other
}

struct DirectoryHome: Sendable, Equatable {
    var id: UUID
    var name: String
}

struct DirectoryRoom: Sendable, Equatable {
    var id: UUID
    var homeID: UUID
    var name: String
}

struct DirectoryZone: Sendable, Equatable {
    var id: UUID
    var homeID: UUID
    var name: String
    /// Sorted by the text of the id, so two equal memberships compare equal.
    var roomIDs: [UUID]
}

struct DirectoryDevice: Sendable, Equatable {
    var id: UUID
    var homeID: UUID
    var name: String
    var manufacturer: String?
    var model: String?
    var category: String
    var firstSeen: Date
    /// The last inventory that showed the device; a device that is not seen any more stays in the directory.
    var lastSeen: Date
}

struct DirectoryFunction: Sendable, Equatable {
    var id: UUID
    /// `nil` for an orphaned function: the history of a service whose device is gone from HomeKit.
    var deviceID: UUID?
    var kind: DeviceFunctionKind
    var name: String
    var lastSeen: Date
}

/// Where a device stood and when: a placement is never overwritten or deleted, it only ends.
struct DirectoryPlacement: Sendable, Equatable {
    var id: UUID
    var deviceID: UUID
    var roomID: UUID
    var from: Date
    var until: Date?
}

/// A current address of HomeKit for a device (accessory) or a function (service and its characteristics): valid for
/// one installation of the adapter and learned again from each inventory.
struct DirectoryAddress: Sendable, Hashable, Comparable {
    enum Level: String, Sendable { case accessory, service, characteristic }
    var level: Level
    var identifier: String
    /// The HomeKit type of a characteristic.
    var characteristicType: String?

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.level.rawValue, lhs.identifier, lhs.characteristicType ?? "") < (rhs.level.rawValue, rhs.identifier, rhs.characteristicType ?? "")
    }
}

/// The names of the features by which a device or function is recognised.
enum FeatureName {
    static let serialNumber = "serialNumber"
    static let manufacturer = "manufacturer"
    static let model = "model"
    static let matterNodeID = "matterNodeID"
    static let roomName = "roomName"
    static let name = "name"
    static let matterEndpointID = "matterEndpointID"
    static let kind = "kind"
}

/// Everything the directory knows. The reconciler works on a copy and reports the difference as `DirectoryChanges`.
struct DirectorySnapshot: Sendable, Equatable {
    var homes: [DirectoryHome] = []
    var rooms: [DirectoryRoom] = []
    var zones: [DirectoryZone] = []
    var devices: [DirectoryDevice] = []
    var functions: [DirectoryFunction] = []
    var placements: [DirectoryPlacement] = []
    /// The features of a device or function by its id.
    var features: [UUID: [String: String]] = [:]
    var addresses: [UUID: [DirectoryAddress]] = [:]

    /// What changed against `old`: new or changed records, opened and ended placements, changed feature and address sets.
    func changes(since old: DirectorySnapshot) -> DirectoryChanges {
        func changed<T: Equatable>(_ new: [T], _ old: [T], id: KeyPath<T, UUID>) -> [T] {
            let before = Dictionary(uniqueKeysWithValues: old.map { ($0[keyPath: id], $0) })
            return new.filter { before[$0[keyPath: id]] != $0 }
        }
        let oldPlacements = Dictionary(uniqueKeysWithValues: old.placements.map { ($0.id, $0) })
        var changes = DirectoryChanges()
        changes.homes = changed(homes, old.homes, id: \.id)
        changes.rooms = changed(rooms, old.rooms, id: \.id)
        changes.zones = changed(zones, old.zones, id: \.id)
        changes.devices = changed(devices, old.devices, id: \.id)
        changes.functions = changed(functions, old.functions, id: \.id)
        changes.openedPlacements = placements.filter { oldPlacements[$0.id] == nil }
        for placement in placements {
            if let before = oldPlacements[placement.id], before.until == nil, let until = placement.until {
                changes.endedPlacements[placement.id] = until
            }
        }
        changes.featureSets = features.filter { old.features[$0.key] != $0.value }
        changes.addressSets = addresses.filter { old.addresses[$0.key] != $0.value }
        return changes
    }

    /// Applies changes the way a store must: records are replaced by id, a placement is only opened or ended once.
    mutating func apply(_ changes: DirectoryChanges) {
        func upsert<T>(_ items: [T], into array: inout [T], id: KeyPath<T, UUID>) {
            for item in items {
                if let index = array.firstIndex(where: { $0[keyPath: id] == item[keyPath: id] }) {
                    array[index] = item
                } else {
                    array.append(item)
                }
            }
        }
        upsert(changes.homes, into: &homes, id: \.id)
        upsert(changes.rooms, into: &rooms, id: \.id)
        upsert(changes.zones, into: &zones, id: \.id)
        upsert(changes.devices, into: &devices, id: \.id)
        upsert(changes.functions, into: &functions, id: \.id)
        for placement in changes.openedPlacements where !placements.contains(where: { $0.id == placement.id }) {
            placements.append(placement)
        }
        for (id, until) in changes.endedPlacements {
            if let index = placements.firstIndex(where: { $0.id == id }), placements[index].until == nil {
                placements[index].until = until
            }
        }
        features.merge(changes.featureSets) { _, new in new }
        addresses.merge(changes.addressSets) { _, new in new }
    }
}

struct DirectoryChanges: Sendable, Equatable {
    var homes: [DirectoryHome] = []
    var rooms: [DirectoryRoom] = []
    var zones: [DirectoryZone] = []
    var devices: [DirectoryDevice] = []
    var functions: [DirectoryFunction] = []
    var openedPlacements: [DirectoryPlacement] = []
    /// Placement id to the moment it ended.
    var endedPlacements: [UUID: Date] = [:]
    var featureSets: [UUID: [String: String]] = [:]
    var addressSets: [UUID: [DirectoryAddress]] = [:]

    var isEmpty: Bool { self == DirectoryChanges() }
}

/// The directory's storage. Nothing here deletes or overwrites a placement.
protocol DeviceDirectoryStore: Sendable {
    func snapshot() async throws -> DirectorySnapshot
    func apply(_ changes: DirectoryChanges) async throws
}
