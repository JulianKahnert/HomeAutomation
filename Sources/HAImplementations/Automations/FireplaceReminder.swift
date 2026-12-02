//
//  FireplaceReminder.swift
//  HAImplementations
//

import Foundation
import HAModels

/// Asks "Kamin an?" by push when the temperature in the fireplace room rises quickly (glossary: fireplace reminder).
///
/// A sensor with a target temperature (the sensor of a radiator) asks only above that target: while the radiator heats
/// the room up to its target, a quick rise is the radiator, not the fireplace.
///
/// It never switches the fireplace: the push carries the fireplace category, whose action switches it on.
public struct FireplaceReminder: Automatable {
    public var isActive = true
    public let name: String
    /// The room with the fireplace the reminder is about.
    public let room: FireplaceRoom
    public let roomSensor: FunctionQuery
    /// The rise in °C within `window` that triggers the reminder.
    public let riseInC: Double
    /// The time span the rise is measured over.
    public let window: TimeInterval
    /// No second reminder before this much time has passed since the last one.
    public let minInterval: TimeInterval

    public init(_ name: String? = nil, room: FireplaceRoom, roomSensor: FunctionQuery, riseInC: Double = 1.0, window: TimeInterval = 30 * 60, minInterval: TimeInterval = 2 * 3600) {
        self.name = name ?? "fireplace-reminder-\(room.home.name)-\(room.room.name)"
        self.room = room
        self.roomSensor = roomSensor
        self.riseInC = riseInC
        self.window = window
        self.minInterval = minInterval
    }

    public func shouldTrigger(with event: HomeEvent, using homeManager: HomeManagable) async throws -> Bool {
        guard case .change(let item) = event, roomSensor.matches(item),
              let current = item.temperatureInC?.value else { return false }
        guard let roomID = await homeManager.roomID(home: room.home, room: room.room) else { return false }
        guard await !Fireplace.state(of: roomID, with: homeManager).isOn else { return false }
        if let last = await homeManager.lastNotificationDate(id: Fireplace.reminderNotificationId(for: room)),
           item.timestamp.timeIntervalSince(last) < minInterval { return false }

        let history = await homeManager.getEntityHistory(with: roomSensor, since: item.timestamp.addingTimeInterval(-window))
        guard let lowest = history.compactMap({ $0.temperatureInC?.value }).min(), current - lowest >= riseInC else { return false }
        guard let target = await homeManager.getCurrentEntities(matching: targetQuery).compactMap(\.targetTemperatureInC).max() else { return true }
        return current > target
    }

    /// The target temperature of the function that holds the sensor; a room sensor without a radiator has none.
    private var targetQuery: FunctionQuery {
        FunctionQuery(home: roomSensor.home, room: roomSensor.room, kind: .targetTemperature, device: roomSensor.device, function: roomSensor.function)
    }

    public func execute(using homeManager: HomeManagable) async throws {
        await homeManager.deliver(.push(title: "Kamin an?",
                               message: "Heizkörper ausschalten",
                               id: Fireplace.reminderNotificationId(for: room),
                               category: Fireplace.notificationCategory))
    }
}
