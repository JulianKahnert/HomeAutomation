//
//  DeviceModels.swift
//  HAModels
//

import Foundation

/// One device of the home as the app lists it. The server derives everything here; the app calculates nothing.
public struct DeviceListItem: Sendable, Equatable, Identifiable, Hashable {
    public let id: UUID
    public let name: String
    /// HomeKit's category of the accessory, text for the subtitle only.
    public let category: String
    /// The kinds of the device's functions (raw values), the app picks a symbol from them.
    public let functionKinds: [String]
    public let homeId: UUID
    public let homeName: String
    /// The room of the open placement; `nil` for a device without one.
    public let roomId: UUID?
    public let roomName: String?
    /// The zones of that room, sorted by name.
    public let zoneNames: [String]
    public let hasBattery: Bool
    /// The last battery level in percent; `nil` without any value.
    public let batteryLevel: Int?
    public let isReachable: Bool
    /// The last report of the device; `nil` when it never reported.
    public let lastSeen: Date?

    public init(id: UUID,
                name: String,
                category: String,
                functionKinds: [String] = [],
                homeId: UUID,
                homeName: String,
                roomId: UUID?,
                roomName: String?,
                zoneNames: [String] = [],
                hasBattery: Bool,
                batteryLevel: Int?,
                isReachable: Bool,
                lastSeen: Date?) {
        self.id = id
        self.name = name
        self.category = category
        self.functionKinds = functionKinds
        self.homeId = homeId
        self.homeName = homeName
        self.roomId = roomId
        self.roomName = roomName
        self.zoneNames = zoneNames
        self.hasBattery = hasBattery
        self.batteryLevel = batteryLevel
        self.isReachable = isReachable
        self.lastSeen = lastSeen
    }
}

/// The current value of one property of a function.
public struct DeviceProperty: Sendable, Equatable, Identifiable, Hashable {
    public var id: String { "\(functionId.uuidString)/\(valueKind)" }
    public let functionId: UUID
    public let functionName: String
    public let functionKind: String
    /// The raw value of the `CharacteristicsType`.
    public let valueKind: String
    public let value: Value?
    public let timestamp: Date?

    public init(functionId: UUID, functionName: String, functionKind: String, valueKind: String, value: Value?, timestamp: Date?) {
        self.functionId = functionId
        self.functionName = functionName
        self.functionKind = functionKind
        self.valueKind = valueKind
        self.value = value
        self.timestamp = timestamp
    }
}

/// Where a device stood and when.
public struct DevicePlacementInfo: Sendable, Equatable, Identifiable, Hashable {
    public var id: String { "\(roomId.uuidString)/\(from.timeIntervalSince1970)" }
    public let roomId: UUID
    public let roomName: String
    public let from: Date
    public let until: Date?

    public init(roomId: UUID, roomName: String, from: Date, until: Date?) {
        self.roomId = roomId
        self.roomName = roomName
        self.from = from
        self.until = until
    }
}

public struct DeviceDetail: Sendable, Equatable, Hashable {
    public let device: DeviceListItem
    public let properties: [DeviceProperty]
    /// Oldest first.
    public let placements: [DevicePlacementInfo]

    public init(device: DeviceListItem, properties: [DeviceProperty], placements: [DevicePlacementInfo]) {
        self.device = device
        self.properties = properties
        self.placements = placements
    }
}
