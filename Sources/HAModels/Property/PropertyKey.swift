//
//  PropertyKey.swift
//  HAModels
//

import Foundation

/// The level a property hangs on (glossary: Eigenschaft): the function of a device, a room or a home. A value without a
/// device hangs on the level it describes; there is no invented room for it.
public enum PropertyOwner: Hashable, Sendable, Codable, CustomStringConvertible {
    case function(FunctionID)
    case room(RoomID)
    case home(HomeID)

    public enum Level: String, Sendable, Codable, CaseIterable {
        case function, room, home
    }

    /// Read on every match of a report, so it does not build the id.
    public var level: Level {
        switch self {
        case .function: return .function
        case .room: return .room
        case .home: return .home
        }
    }

    /// The UUID of the level, whichever it is.
    public var rawID: UUID {
        switch self {
        case .function(let id): return id.raw
        case .room(let id): return id.raw
        case .home(let id): return id.raw
        }
    }

    public init(level: Level, id: UUID) {
        switch level {
        case .function: self = .function(FunctionID(id))
        case .room: self = .room(RoomID(id))
        case .home: self = .home(HomeID(id))
        }
    }

    public var description: String { "\(level.rawValue):\(rawID.uuidString)" }

    private enum CodingKeys: String, CodingKey { case level, id }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(level: try container.decode(Level.self, forKey: .level), id: try container.decode(UUID.self, forKey: .id))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(level, forKey: .level)
        try container.encode(rawID, forKey: .id)
    }
}

/// What one value series is stored and addressed under: the level it hangs on plus its type (glossary: Eigenschaft). It
/// needs no identity of its own and carries no device name, so a renamed or moved device keeps its key (ADR-010). The one
/// exception is the optional `name` of a measuring point (glossary: Messstelle, ADR-014): it tells several values of one type
/// on one level apart, such as the flow and the return temperature of a room. Every other key has none.
public struct PropertyKey: Hashable, Sendable, Codable, CustomStringConvertible {
    public let owner: PropertyOwner
    public let type: CharacteristicsType
    /// The name of the measuring point; `nil` for every property that is the only one of its type on its level. A payload
    /// without it decodes to `nil`, and `nil` is not encoded.
    public let name: String?

    /// The longest name the storage holds (`entities.name`, `maxLength` in `openapi.yaml`).
    public static let maxNameLength = 64

    public init(owner: PropertyOwner, type: CharacteristicsType, name: String? = nil) {
        self.owner = owner
        self.type = type
        self.name = name
    }

    /// A function has no measuring point: a measuring point exists only for values the server owns, on a room or a home (ADR-014).
    public init(function: FunctionID, type: CharacteristicsType) { self.init(owner: .function(function), type: type) }
    public init(room: RoomID, type: CharacteristicsType, name: String? = nil) { self.init(owner: .room(room), type: type, name: name) }
    public init(home: HomeID, type: CharacteristicsType, name: String? = nil) { self.init(owner: .home(home), type: type, name: name) }

    /// The function the property hangs on; `nil` for a property of a room or a home.
    public var function: FunctionID? {
        if case .function(let id) = owner { return id }
        return nil
    }

    public var description: String { "\(owner)/\(type.rawValue)" + (name.map { "[\($0)]" } ?? "") }
}

/// Where a report came from, by names, at the moment of the report (ADR-011): a device that moved reports from its new room,
/// never from the old. The names identify nothing and are never stored. A property of a home has neither room nor device,
/// one of a room has no device.
public struct Place: Hashable, Sendable, Codable, CustomStringConvertible {
    public let home: HomeName
    public let room: RoomName?
    public let device: DeviceName?
    public let function: FunctionName?

    public init(home: HomeName, room: RoomName? = nil, device: DeviceName? = nil, function: FunctionName? = nil) {
        self.home = home
        self.room = room
        self.device = device
        self.function = function
    }

    /// What a list shows for the device: its name, else its function's.
    public var deviceLabel: String? { device?.name ?? function?.name }

    public var description: String { describing(kind: nil) }

    /// "home | room | kind | device: 'x' | function: 'y'", for deploy errors and logs; what is missing is left out.
    func describing(kind: CharacteristicsType?) -> String {
        [home.name, room?.name, kind?.rawValue, device.map { "device: '\($0.name)'" }, function.map { "function: '\($0.name)'" }]
            .compactMap { $0 }.joined(separator: " | ")
    }
}

/// A report as the automations see it: the item and the place of the device at the moment of the report, resolved once on
/// arrival so ``FunctionQuery/matches(_:)`` needs no lookup. The typed accessors of the item are reachable on the reading.
@dynamicMemberLookup
public struct Reading: Sendable, Hashable, Codable, CustomStringConvertible {
    public let item: EntityStorageItem
    public let place: Place

    public init(_ item: EntityStorageItem, place: Place) {
        self.item = item
        self.place = place
    }

    public init(key: PropertyKey, place: Place, value: Value?, timestamp: Date = Date(), origin: Origin = .homekit) {
        let item = value.flatMap { EntityStorageItem(key: key, timestamp: timestamp, value: $0, origin: origin) }
            ?? EntityStorageItem(key: key, timestamp: timestamp, origin: origin)
        self.init(item, place: place)
    }

    public var key: PropertyKey { item.key }
    public var value: Value? { item.value }
    public var timestamp: Date { item.timestamp }
    public var origin: Origin { item.origin }

    public subscript<T>(dynamicMember keyPath: KeyPath<EntityStorageItem, T>) -> T { item[keyPath: keyPath] }

    public var description: String { "\(place) \(key.type.rawValue) = \(value.map { "\($0)" } ?? "nil")" }
}
