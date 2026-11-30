//
//  FunctionQuery.swift
//  HAModels
//

import Foundation

/// The name of a home as HomeKit knows it (glossary: Zuhause). A type of its own, so a home never passes for a room, a
/// device name or any other text.
public struct HomeName: Sendable, Codable, Hashable, Comparable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let name: String

    public init(_ name: String) { self.name = name }
    public init(stringLiteral value: String) { self.name = value }
    public init(from decoder: any Decoder) throws { name = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(name)
    }

    public var description: String { name }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.name < rhs.name }
}

/// The name of a room as HomeKit knows it (glossary: Raum). The room of a home; two homes may have a room of the same name.
public struct RoomName: Sendable, Codable, Hashable, Comparable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let name: String

    public init(_ name: String) { self.name = name }
    public init(stringLiteral value: String) { self.name = value }
    public init(from decoder: any Decoder) throws { name = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(name)
    }

    public var description: String { name }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.name < rhs.name }
}

/// The name of a device as HomeKit knows it (glossary: Gerät), an accessory. A type of its own, so a device name never passes for a function name, a room or any other text.
public struct DeviceName: Sendable, Codable, Hashable, Comparable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let name: String

    public init(_ name: String) { self.name = name }
    public init(stringLiteral value: String) { self.name = value }
    public init(from decoder: any Decoder) throws { name = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(name)
    }

    public var description: String { name }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.name < rhs.name }
}

/// The name of a function as HomeKit knows it (glossary: Funktion), a service of an accessory. A type of its own, so a function name never passes for a device name or any other text.
public struct FunctionName: Sendable, Codable, Hashable, Comparable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let name: String

    public init(_ name: String) { self.name = name }
    public init(stringLiteral value: String) { self.name = value }
    public init(from decoder: any Decoder) throws { name = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(name)
    }

    public var description: String { name }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.name < rhs.name }
}

/// What a configuration writes for a device class: the home, the room and, optionally, the names of the device and of
/// its function. The kind (Art) is not part of it: the Swift type of the device class says it.
public struct DeviceQuery: Sendable, Codable, Hashable, CustomStringConvertible {
    public let home: HomeName
    public let room: RoomName
    /// The name of the device (an accessory in HomeKit); `nil` matches every device.
    public let device: DeviceName?
    /// The name of the function (a service in HomeKit), for a device with several functions of one kind (a power strip);
    /// `nil` matches every function.
    public let function: FunctionName?

    public init(home: HomeName, room: RoomName, device: DeviceName? = nil, function: FunctionName? = nil) {
        self.home = home
        self.room = room
        self.device = device
        self.function = function
    }

    public var description: String {
        Place(home: home, room: room, device: device, function: function).description
    }
}

/// An automation names a place, not a device (ADR-010): home, room and kind are mandatory, the names of device and
/// function narrow it. Every function that fits counts. It never names an identity (serial number, node id, server id).
///
/// The kind is stored with the query: a device class (`EveMotion`) is stored by its base class (`MotionSensorDevice`),
/// so the Swift type is gone after decoding, but the query carries what it asked for.
public struct FunctionQuery: Sendable, Codable, Hashable, CustomStringConvertible {
    public let home: HomeName
    public let room: RoomName
    public let kind: CharacteristicsType
    public let device: DeviceName?
    public let function: FunctionName?

    public init(home: HomeName, room: RoomName, kind: CharacteristicsType, device: DeviceName? = nil, function: FunctionName? = nil) {
        self.home = home
        self.room = room
        self.kind = kind
        self.device = device
        self.function = function
    }

    public init(_ query: DeviceQuery, kind: CharacteristicsType) {
        self.init(home: query.home, room: query.room, kind: kind, device: query.device, function: query.function)
    }

    public var description: String {
        Place(home: home, room: room, device: device, function: function).describing(kind: kind)
    }

    /// Whether a report fits the query. Synchronous and pure, so an automation decides without waiting for other work; the
    /// place is the one at the moment of the report, so a moved device never fits the query of its old room.
    public func matches(_ reading: Reading) -> Bool {
        // A server-owned type is found only on its own level, so a plan target never passes for a radiator's.
        // The cheap test first: most queries of a configuration ask for another type.
        guard reading.item.key.type == kind, reading.item.key.owner.level == (kind.serverOwnedLevel ?? .function) else { return false }
        return matches(place: reading.place, type: kind)
    }

    /// Whether a property of `type` that stands at `place` fits the query.
    public func matches(place: Place, type: CharacteristicsType) -> Bool {
        if kind.serverOwnedLevel == .home { return type == kind && place.home == home }
        return type == kind && place.home == home && place.room == room
            && (device == nil || device == place.device)
            && (function == nil || function == place.function)
    }

    /// Whether the report fits any of the queries.
    public static func matches(_ reading: Reading, anyOf queries: [FunctionQuery]) -> Bool {
        queries.contains { $0.matches(reading) }
    }

    /// The query for another kind of the same device or function (the battery of a motion sensor).
    public func with(kind: CharacteristicsType) -> FunctionQuery {
        FunctionQuery(home: home, room: room, kind: kind, device: device, function: function)
    }
}

/// One property of a device in the directory: the key its values are stored under, the place it stands at now and the
/// device it belongs to. The ids are for the server and the app (to open the device); an automation never sees them.
public struct FunctionEntry: Sendable, Hashable {
    public let key: PropertyKey
    public let place: Place
    public let deviceID: DeviceID?

    public init(key: PropertyKey, place: Place, deviceID: DeviceID? = nil) {
        self.key = key
        self.place = place
        self.deviceID = deviceID
    }

    public var type: CharacteristicsType { key.type }
}

/// The homes and rooms of the directory, by identity: what resolves the level of a value that hangs on a home or a room.
public struct LevelDirectory: Sendable, Equatable {
    public struct Home: Sendable, Equatable, Hashable {
        public let id: HomeID
        public let name: HomeName
        public init(id: HomeID, name: HomeName) { self.id = id; self.name = name }
    }

    public struct Room: Sendable, Equatable, Hashable {
        public let id: RoomID
        public let home: HomeID
        public let name: RoomName
        public init(id: RoomID, home: HomeID, name: RoomName) { self.id = id; self.home = home; self.name = name }
    }

    public var homes: [Home]
    public var rooms: [Room]

    public init(homes: [Home] = [], rooms: [Room] = []) {
        self.homes = homes
        self.rooms = rooms
    }

    public func homeID(named name: HomeName) -> HomeID? { homes.first { $0.name == name }?.id }

    public func roomID(home: HomeName, room: RoomName) -> RoomID? {
        guard let homeID = homeID(named: home) else { return nil }
        return rooms.first { $0.home == homeID && $0.name == room }?.id
    }

    /// The place of a home or a room; `nil` for a function (its place comes with the entry) or an unknown level.
    public func place(of owner: PropertyOwner) -> Place? {
        switch owner {
        case .function:
            return nil
        case .home(let id):
            return homes.first { $0.id == id }.map { Place(home: $0.name) }
        case .room(let id):
            guard let room = rooms.first(where: { $0.id == id }), let home = homes.first(where: { $0.id == room.home }) else { return nil }
            return Place(home: home.name, room: room.name)
        }
    }
}

/// The directory in memory: the properties of every device as HomeKit shows them now. A question scans the list (no
/// index is built), so an answer is never older than the last inventory (ADR-010).
public protocol FunctionDirectory: Sendable {
    /// Every property of the directory, in a stable order.
    func entries() async -> [FunctionEntry]
    /// The homes and rooms, by identity.
    func levels() async -> LevelDirectory
    /// Where the property stands now; `nil` for a property the directory does not know.
    func place(of key: PropertyKey) async -> Place?
}

public extension FunctionDirectory {
    /// The properties that fit `query`, in the order of the directory: all of them count. A value the server owns hangs on
    /// the room or the home the query names, not on a device.
    func keys(matching query: FunctionQuery) async -> [PropertyKey] {
        switch query.kind.serverOwnedLevel {
        case .home:
            guard let home = await levels().homeID(named: query.home) else { return [] }
            return [PropertyKey(home: home, type: query.kind)]
        case .room:
            guard let room = await levels().roomID(home: query.home, room: query.room) else { return [] }
            return [PropertyKey(room: room, type: query.kind)]
        case .function, nil:
            break
        }
        return await entries().filter { query.matches(place: $0.place, type: $0.type) }.map(\.key)
    }

    /// The properties that fit `query`, with their ids: what the app needs to open them.
    func entries(matching query: FunctionQuery) async -> [FunctionEntry] {
        await entries().filter { query.matches(place: $0.place, type: $0.type) }
    }

    /// Where the property stands now; `nil` for a property the directory does not know (also one that moved away since a
    /// queued report named it).
    func place(of key: PropertyKey) async -> Place? {
        if case .function = key.owner { return await entries().first { $0.key == key }?.place }
        return await levels().place(of: key.owner)
    }
}

/// A directory that knows nothing: HomeKit has no devices yet, or a test brings none.
public struct EmptyFunctionDirectory: FunctionDirectory {
    public init() {}
    public func entries() async -> [FunctionEntry] { [] }
    public func levels() async -> LevelDirectory { LevelDirectory() }
}

/// A directory with a fixed list, for tests and previews.
public struct StaticFunctionDirectory: FunctionDirectory {
    private let list: [FunctionEntry]
    private let levelList: LevelDirectory

    public init(_ list: [FunctionEntry], levels: LevelDirectory = LevelDirectory()) {
        self.list = list
        self.levelList = levels
    }

    public func entries() async -> [FunctionEntry] { list }
    public func levels() async -> LevelDirectory { levelList }
}
