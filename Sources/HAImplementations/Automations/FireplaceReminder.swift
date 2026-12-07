//
//  FireplaceReminder.swift
//  HAImplementations
//

import Foundation
import HAModels

/// Asks "Ist der Kamin an?" with a Live Activity on every device when the temperature in the fireplace room rises
/// quickly (glossary: fireplace reminder).
///
/// A sensor with a target temperature (the sensor of a radiator) asks only above that target: while the radiator heats
/// the room up to its target, a quick rise is the radiator, not the fireplace.
///
/// It never switches the fireplace: the answer "Ja" does, from the app. The server keeps no state of the reminder:
/// it ends the Live Activity on every device when the fireplace goes on, and `Fireplace.answerTimeout` after it
/// sent it (a clock event within `endGrace` of that moment), and the minimum interval counts from the last delivery
/// of this server process. The end of a reminder is delivered once, and a fireplace switched on ends one only while it
/// is outstanding; the server remembers the ended reminder in memory only. A reminder swiped away counts as no answer.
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
    /// Which sent reminder already got its end; memory of this server process, not part of the configuration.
    private let ended = EndedReminder()

    private enum CodingKeys: String, CodingKey {
        case isActive, name, room, roomSensor, riseInC, window, minInterval
    }

    public init(_ name: String? = nil, room: FireplaceRoom, roomSensor: FunctionQuery, riseInC: Double = 1.0, window: TimeInterval = 30 * 60, minInterval: TimeInterval = 2 * 3600) {
        self.name = name ?? "fireplace-reminder-\(room.home.name)-\(room.room.name)"
        self.room = room
        self.roomSensor = roomSensor
        self.riseInC = riseInC
        self.window = window
        self.minInterval = minInterval
    }

    /// A clock event this late after the reminder's end still ends it, so a missed minute does not leave it standing.
    static let endGrace: TimeInterval = 5 * 60

    public func shouldTrigger(with event: HomeEvent, using homeManager: HomeManagable) async throws -> Bool {
        switch event {
        case .time(let date):
            guard let sent = await homeManager.lastNotificationDate(id: Fireplace.reminderNotificationId(for: room)),
                  !ended.hasEnded(sent) else { return false }
            let end = sent.addingTimeInterval(Fireplace.answerTimeout)
            return date >= end && date < end.addingTimeInterval(Self.endGrace)
        case .change(let item):
            // "Ja" (or the toolbar button) switched the fireplace on: that answers a reminder that is still outstanding.
            if room.stateQuery.matches(item) {
                guard item.isFireplaceOn == true,
                      let sent = await homeManager.lastNotificationDate(id: Fireplace.reminderNotificationId(for: room)) else { return false }
                return !ended.hasEnded(sent) && item.timestamp < sent.addingTimeInterval(Fireplace.answerTimeout)
            }
            return try await shouldRemind(after: item, using: homeManager)
        case .sunrise, .sunset, .serverStarted, .configDeployed:
            return false
        }
    }

    private func shouldRemind(after item: Reading, using homeManager: HomeManagable) async throws -> Bool {
        guard roomSensor.matches(item), let current = item.temperatureInC?.value else { return false }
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
        try await execute(using: homeManager, on: AutomationRunContext.event, now: Date())
    }

    func execute(using homeManager: HomeManagable, on event: HomeEvent?, now: Date) async throws {
        if isEnd(event) {
            if let sent = await homeManager.lastNotificationDate(id: Fireplace.reminderNotificationId(for: room)) {
                ended.markEnded(sent)
            }
            log.info("Ending the fireplace reminder on every device")
            await homeManager.deliver(.endLiveActivities(activityType: FireplaceContentState.activityTypeName, finalContentState: FireplaceContentState.ended))
            return
        }
        guard let roomID = await homeManager.roomID(home: room.home, room: room.room) else { return }
        let endsAt = now.addingTimeInterval(Fireplace.answerTimeout)
        let contentState = FireplaceContentState(roomId: roomID.raw.uuidString, since: now, endsAt: endsAt, kind: .reminder)
        let options = LiveActivityOptions(alert: .init(title: "Ist der Kamin an?", body: "Dann schaltet der Server die Heizkörper aus."),
                                          staleDate: endsAt,
                                          priority: .high)
        await homeManager.deliver(.liveActivity(contentState: contentState,
                                                activityName: FireplaceContentState.activityTypeName,
                                                options: options,
                                                id: Fireplace.reminderNotificationId(for: room)))
    }

    /// The clock event of the reminder's end, or the fireplace switched on.
    private func isEnd(_ event: HomeEvent?) -> Bool {
        switch event {
        case .time?: return true
        case .change(let reading)?: return room.stateQuery.matches(reading)
        default: return false
        }
    }
}

/// The send date of the reminder that was ended last, so its end is delivered once.
private final class EndedReminder: @unchecked Sendable {
    private let lock = NSLock()
    private var sent: Date?

    func hasEnded(_ date: Date) -> Bool { lock.withLock { sent == date } }
    func markEnded(_ date: Date) { lock.withLock { sent = date } }
}
