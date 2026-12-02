//
//  RoomContact.swift
//  HAModels
//

import Foundation

/// A contact that switches the radiators of a room off while it is open (glossary: contact): a window
/// contact or the fireplace (on = open). One rule for all of them; only how "open" is read differs.
public enum RoomContact: Codable, Sendable {
    case window(ContactSensorDevice)
    /// The fireplace mode of a fireplace room the server holds; on counts as open (glossary: fireplace mode). `radiators`
    /// are the radiators of the room it switches off; `nil` for all of them.
    case fireplace(FireplaceRoom, radiators: [RadiatorDevice]? = nil)

    /// Whether the report is of this contact: a window contact by its query (every contact that fits counts, and only
    /// while the device stands in that room), the fireplace by its query of the fireplace room. Synchronous: the reading
    /// carries its place.
    public func isReported(by reading: Reading) -> Bool {
        switch self {
        case .window(let sensor):
            return sensor.contactSensorQuery.matches(reading)
        case .fireplace(let room, _):
            return room.stateQuery.matches(reading)
        }
    }

    /// Whether this contact switches `radiator` off while it is open: a window all radiators of the room,
    /// the fireplace the radiators it lists (all when it lists none).
    public func affects(_ radiator: RadiatorDevice) -> Bool {
        switch self {
        case .window:
            return true
        case .fireplace(_, let radiators):
            guard let radiators else { return true }
            return radiators.contains { $0.heatingQuery == radiator.heatingQuery }
        }
    }

    /// The reason of the radiator writes this contact causes.
    public var reason: HeatingWriteReason {
        switch self {
        case .window: return .window
        case .fireplace: return .fireplace
        }
    }

    /// How long the contact has to stay open before the room goes off: the window delay for a window,
    /// none for the fireplace, which the owner switched on on purpose.
    public func delay(in configuration: HeatingConfiguration) -> TimeInterval {
        switch self {
        case .window: return configuration.windowDelay
        case .fireplace: return 0
        }
    }

    /// Whether `item`, a state of this contact's entity, says open. An item without the value counts as closed.
    public func isOpen(_ item: EntityStorageItem) -> Bool {
        source.isOpen(item)
    }

    /// The event source of this contact.
    public var source: HeatingEventSource {
        switch self {
        case .window:
            return .window
        case .fireplace:
            return .fireplace
        }
    }

    /// The current state of the contact, or `nil` when it is unreachable or unknown. The caller treats
    /// `nil` as closed ("unreachable = closed"). The fireplace counts since its last change;
    /// never switched, it is unknown, so off. A window with several contacts is open while any of them is: it counts
    /// since the first of the open ones opened.
    public func currentState(with homeManager: HomeManagable) async -> (isOpen: Bool, since: Date)? {
        switch self {
        case .fireplace(let room, _):
            guard let key = await homeManager.resolve(room.stateQuery).first, let item = await homeManager.currentEntity(with: key) else { return nil }
            return (isOpen(item), item.timestamp)
        case .window(let sensor):
            let items = await homeManager.getCurrentEntities(matching: sensor.contactSensorQuery)
            guard !items.isEmpty else { return nil }
            let open = items.filter { isOpen($0) }
            if let first = open.map(\.timestamp).min() { return (true, first) }
            return (false, items.map(\.timestamp).max() ?? Date())
        }
    }
}
