//
//  SendNotification.swift
//  HAImplementations
//

import Foundation
import HAModels

/// Sends a push when a condition over device and room states becomes true (glossary: send notification).
///
/// A report triggers it only when it is the one that arms a part of the condition (a switch that is now on, a contact that
/// is now open) and the whole condition holds afterwards. A report that makes a part false never triggers, except with
/// `retractWhenCleared`: then the report that clears the condition after this automation sent its push retracts that push
/// from the phones (glossary: send notification).
public struct SendNotification: Automatable {
    public var isActive = true
    public let name: String
    public let when: Condition
    public let title: String
    public let message: String
    /// How hard the push tries to reach the user, see ``InterruptionLevel``; `.active` when a config does not say.
    public let interruptionLevel: InterruptionLevel
    /// Whether a push that was sent is removed from the notification centre once the condition no longer holds.
    public let retractWhenCleared: Bool
    /// Whether this automation sent its push since it last retracted it; lost at a server restart, then nothing is retracted.
    private let sentPush = SentPush()

    public init(_ name: String, when: Condition, title: String, message: String, retractWhenCleared: Bool = false, interruptionLevel: InterruptionLevel = .active) {
        self.name = name
        self.when = when
        self.title = title
        self.message = message
        self.retractWhenCleared = retractWhenCleared
        self.interruptionLevel = interruptionLevel
    }

    private enum CodingKeys: String, CodingKey {
        case isActive, name, when, title, message, retractWhenCleared, interruptionLevel
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isActive = try container.decodeIfPresent(Bool.self, forKey: .isActive) ?? true
        name = try container.decode(String.self, forKey: .name)
        when = try container.decode(Condition.self, forKey: .when)
        title = try container.decode(String.self, forKey: .title)
        message = try container.decode(String.self, forKey: .message)
        retractWhenCleared = try container.decodeIfPresent(Bool.self, forKey: .retractWhenCleared) ?? false
        interruptionLevel = try container.decodeIfPresent(InterruptionLevel.self, forKey: .interruptionLevel) ?? .active
    }

    private var pushId: String { "send-notification|\(name)" }

    /// What has to hold for the push. A leaf is false while its property is unreadable. The public API is typed, so a
    /// leaf of the wrong kind cannot be configured.
    public indirect enum Condition: Codable, Sendable {
        case queryOn(FunctionQuery)
        case queryOpen(FunctionQuery)
        case all([Condition])
        case any([Condition])

        /// The fireplace of a room burns.
        public static func isOn(_ room: FireplaceRoom) -> Condition { .queryOn(room.stateQuery) }
        /// A switch is on.
        public static func isOn(_ device: SwitchDevice) -> Condition { .queryOn(device.switchQuery) }
        /// A contact sensor is open; any contact that fits counts.
        public static func isOpen(_ contact: ContactSensorDevice) -> Condition { .queryOpen(contact.contactSensorQuery) }

        /// Whether `reading` is the report of a leaf in its armed state (on, open).
        fileprivate func isArmed(by reading: Reading) -> Bool {
            switch self {
            case .queryOn(let query): return query.matches(reading) && Self.isOn(reading.item) == true
            case .queryOpen(let query): return query.matches(reading) && reading.item.isContactOpen == true
            case .all(let conditions), .any(let conditions): return conditions.contains { $0.isArmed(by: reading) }
            }
        }

        /// Whether `reading` is a report of any leaf, armed or not.
        fileprivate func isReported(by reading: Reading) -> Bool {
            switch self {
            case .queryOn(let query), .queryOpen(let query): return query.matches(reading)
            case .all(let conditions), .any(let conditions): return conditions.contains { $0.isReported(by: reading) }
            }
        }

        /// Evaluates against the current states; the incoming reading stands for its own property.
        fileprivate func holds(after reading: Reading, using homeManager: HomeManagable) async -> Bool {
            switch self {
            case .queryOn(let query):
                return await items(of: query, reading, homeManager).contains { Self.isOn($0) == true }
            case .queryOpen(let query):
                return await items(of: query, reading, homeManager).contains { $0.isContactOpen == true }
            case .all(let conditions):
                for condition in conditions where await !condition.holds(after: reading, using: homeManager) { return false }
                return !conditions.isEmpty
            case .any(let conditions):
                for condition in conditions where await condition.holds(after: reading, using: homeManager) { return true }
                return false
            }
        }

        private func items(of query: FunctionQuery, _ reading: Reading, _ homeManager: HomeManagable) async -> [EntityStorageItem] {
            var items = await homeManager.getCurrentEntities(matching: query)
            guard query.matches(reading) else { return items }
            // The report stands for its property unless the stored state is newer.
            if let stored = items.first(where: { $0.key == reading.key }), stored.timestamp > reading.timestamp {
                return items
            }
            items.removeAll { $0.key == reading.key }
            items.append(reading.item)
            return items
        }

        private static func isOn(_ item: EntityStorageItem) -> Bool? { item.isFireplaceOn ?? item.isDeviceOn }
    }

    public func shouldTrigger(with event: HomeEvent, using homeManager: HomeManagable) async throws -> Bool {
        guard case .change(let reading) = event else { return false }
        if when.isArmed(by: reading) {
            return await when.holds(after: reading, using: homeManager)
        }
        guard retractWhenCleared, sentPush.isSent, when.isReported(by: reading) else { return false }
        return await !when.holds(after: reading, using: homeManager)
    }

    public func execute(using homeManager: HomeManagable) async throws {
        if case .change(let reading)? = AutomationRunContext.event, !when.isArmed(by: reading) {
            sentPush.isSent = false
            await homeManager.deliver(.retract(id: pushId))
            return
        }
        sentPush.isSent = true
        await homeManager.deliver(.push(title: title, message: message, id: pushId, category: nil, interruptionLevel: interruptionLevel))
    }
}

/// Whether the push of one automation was sent and not retracted yet.
private final class SentPush: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSent: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
