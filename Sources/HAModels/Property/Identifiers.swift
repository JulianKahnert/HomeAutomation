//
//  Identifiers.swift
//  HAModels
//

import Foundation

/// Declares one identity type of the server: a UUID the server assigns once and never changes (ADR-010). Four types of
/// their own, so a function never passes for a room and a name is never taken for an identity.
public protocol ServerID: Hashable, Codable, Sendable, Comparable, CustomStringConvertible {
    var raw: UUID { get }
    init(_ raw: UUID)
}

public extension ServerID {
    init() { self.init(UUID()) }

    init(from decoder: any Decoder) throws {
        self.init(try decoder.singleValueContainer().decode(UUID.self))
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(raw)
    }

    var description: String { raw.uuidString }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.raw.uuidString < rhs.raw.uuidString }
}

/// The identity of a function of a device (glossary: Funktion), assigned by the server.
public struct FunctionID: ServerID {
    public let raw: UUID
    public init(_ raw: UUID) { self.raw = raw }
}

/// The identity of a device (glossary: Gerät), assigned by the server.
public struct DeviceID: ServerID {
    public let raw: UUID
    public init(_ raw: UUID) { self.raw = raw }
}

/// The identity of a room of a home (glossary: Raum), assigned by the server. Not the name HomeKit shows: that is a
/// ``RoomName``.
public struct RoomID: ServerID {
    public let raw: UUID
    public init(_ raw: UUID) { self.raw = raw }
}

/// The identity of a home (glossary: Zuhause), assigned by the server. Not the name HomeKit shows: that is a
/// ``HomeName``.
public struct HomeID: ServerID {
    public let raw: UUID
    public init(_ raw: UUID) { self.raw = raw }
}
