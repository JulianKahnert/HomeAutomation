//
//  ServerOwned.swift
//  HAModels
//

import Foundation

/// The values the server keeps itself (glossary: servereigener Wert), none of them behind a device: they hang on the level
/// they describe. The electricity price and the outdoor temperature on the home, the plan target on the room of the
/// heating, the fireplace and its question on the room with the fireplace, the deadline of a window on the function of
/// its contact.
public extension PropertyKey {
    /// Whether the server owns the property: it hangs on a room or a home, or it is the deadline of a window on the function
    /// of its contact. No device reports it. `POST /config` accepts a query for it without HomeKit knowing a device (ADR-009).
    var isServerOwned: Bool { owner.level != .function || type == .deadline }
}

public extension HomeManagable {
    /// A property of `home`, of the measuring point `name` if given; `nil` while the directory does not know the home.
    func key(home: HomeName, type: CharacteristicsType, name: String? = nil) async -> PropertyKey? {
        await homeID(named: home).map { PropertyKey(home: $0, type: type, name: name) }
    }

    /// A property of `room`, of the measuring point `name` if given; `nil` while the directory does not know the room.
    func key(home: HomeName, room: RoomName, type: CharacteristicsType, name: String? = nil) async -> PropertyKey? {
        await roomID(home: home, room: room).map { PropertyKey(room: $0, type: type, name: name) }
    }

    /// The electricity price of `home`.
    func electricityPriceKey(of home: HomeName) async -> PropertyKey? { await key(home: home, type: .energyPrice) }

    /// The outdoor temperature at `home`.
    func outdoorTemperatureKey(of home: HomeName) async -> PropertyKey? { await key(home: home, type: .temperatureSensor) }

    /// The plan target of the heating of `room`.
    func planTargetKey(home: HomeName, room: RoomName) async -> PropertyKey? { await key(home: home, room: room, type: .targetTemperature) }
}
