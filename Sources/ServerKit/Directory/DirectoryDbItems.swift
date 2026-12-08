//
//  DirectoryDbItems.swift
//  HomeAutomationServer
//

import Fluent
import Foundation

// The tables of the device directory; documented in `docs/database-schema.md`. Records are never deleted by the app,
// so every reference is RESTRICT.

final class HomeDbItem: Model, @unchecked Sendable {
    static let schema = "homes"

    @ID(key: .id) var id: UUID?
    @Field(key: "name") var name: String

    init() {}
    init(_ home: DirectoryHome) {
        id = home.id
        name = home.name
    }
}

final class RoomDbItem: Model, @unchecked Sendable {
    static let schema = "rooms"

    @ID(key: .id) var id: UUID?
    @Field(key: "homeId") var homeId: UUID
    @Field(key: "name") var name: String

    init() {}
    init(_ room: DirectoryRoom) {
        id = room.id
        homeId = room.homeID
        name = room.name
    }
}

final class ZoneDbItem: Model, @unchecked Sendable {
    static let schema = "zones"

    @ID(key: .id) var id: UUID?
    @Field(key: "homeId") var homeId: UUID
    @Field(key: "name") var name: String

    init() {}
    init(_ zone: DirectoryZone) {
        id = zone.id
        homeId = zone.homeID
        name = zone.name
    }
}

/// The rooms of a zone: a room is in any number of zones or none.
final class ZoneRoomDbItem: Model, @unchecked Sendable {
    static let schema = "zoneRooms"

    @ID(custom: .id, generatedBy: .database) var id: Int64?
    @Field(key: "zoneId") var zoneId: UUID
    @Field(key: "roomId") var roomId: UUID

    init() {}
    init(zoneId: UUID, roomId: UUID) {
        self.zoneId = zoneId
        self.roomId = roomId
    }
}

final class DeviceDbItem: Model, @unchecked Sendable {
    static let schema = "devices"

    @ID(key: .id) var id: UUID?
    @Field(key: "homeId") var homeId: UUID
    @Field(key: "name") var name: String
    @OptionalField(key: "manufacturer") var manufacturer: String?
    @OptionalField(key: "model") var model: String?
    @Field(key: "category") var category: String
    @Field(key: "firstSeen") var firstSeen: Date
    @Field(key: "lastSeen") var lastSeen: Date

    init() {}
    init(_ device: DirectoryDevice) {
        id = device.id
        update(from: device)
    }

    func update(from device: DirectoryDevice) {
        homeId = device.homeID
        name = device.name.fitted(toScalars: 255)
        manufacturer = device.manufacturer?.fitted(toScalars: 255)
        model = device.model?.fitted(toScalars: 255)
        category = device.category.fitted(toScalars: 255)
        firstSeen = device.firstSeen
        lastSeen = device.lastSeen
    }
}

final class DeviceFunctionDbItem: Model, @unchecked Sendable {
    static let schema = "deviceFunctions"

    @ID(key: .id) var id: UUID?
    @OptionalField(key: "deviceId") var deviceId: UUID?
    @Field(key: "kind") var kind: String
    @Field(key: "name") var name: String
    @Field(key: "lastSeen") var lastSeen: Date

    init() {}
    init(_ function: DirectoryFunction) {
        id = function.id
        update(from: function)
    }

    func update(from function: DirectoryFunction) {
        deviceId = function.deviceID
        kind = function.kind.rawValue
        name = function.name.fitted(toScalars: 255)
        lastSeen = function.lastSeen
    }
}

/// One feature of a device or function (the owner's id is in no other table's column, so it is no foreign key).
final class DirectoryFeatureDbItem: Model, @unchecked Sendable {
    static let schema = "directoryFeatures"

    @ID(custom: .id, generatedBy: .database) var id: Int64?
    @Field(key: "ownerId") var ownerId: UUID
    @Field(key: "name") var name: String
    @Field(key: "value") var value: String

    init() {}
    init(ownerId: UUID, name: String, value: String) {
        self.ownerId = ownerId
        self.name = name
        self.value = value.fitted(toScalars: 255)
    }
}

/// A current HomeKit address of a device or function.
final class DirectoryAddressDbItem: Model, @unchecked Sendable {
    static let schema = "directoryAddresses"

    @ID(custom: .id, generatedBy: .database) var id: Int64?
    @Field(key: "ownerId") var ownerId: UUID
    @Field(key: "level") var level: String
    @Field(key: "identifier") var identifier: String
    @OptionalField(key: "characteristicType") var characteristicType: String?

    init() {}
    init(ownerId: UUID, address: DirectoryAddress) {
        self.ownerId = ownerId
        level = address.level.rawValue
        identifier = address.identifier.fitted(toScalars: 64)
        characteristicType = address.characteristicType?.fitted(toScalars: 64)
    }
}

/// Where a device stood: opened once, ended once, never changed otherwise, never deleted.
final class PlacementDbItem: Model, @unchecked Sendable {
    static let schema = "placements"

    @ID(key: .id) var id: UUID?
    @Field(key: "deviceId") var deviceId: UUID
    @Field(key: "roomId") var roomId: UUID
    @Field(key: "startedAt") var startedAt: Date
    @OptionalField(key: "endedAt") var endedAt: Date?

    init() {}
    init(_ placement: DirectoryPlacement) {
        id = placement.id
        deviceId = placement.deviceID
        roomId = placement.roomID
        startedAt = placement.from
        endedAt = placement.until
    }
}
