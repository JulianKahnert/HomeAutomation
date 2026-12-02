//
//  Fireplace.swift
//  HAModels
//

import Foundation

/// Whether the fireplace burns right now (glossary: fireplace mode) and where its question stands.
/// A fireplace as the app lists it: the room it stands in and its state.
public struct FireplaceInfo: Sendable, Equatable, Identifiable {
    public let roomID: RoomID
    public let roomName: String
    public let homeName: String
    public let state: FireplaceState
    public var id: RoomID { roomID }

    public init(roomID: RoomID, roomName: String, homeName: String, state: FireplaceState) {
        self.roomID = roomID
        self.roomName = roomName
        self.homeName = homeName
        self.state = state
    }
}

public struct FireplaceState: Sendable, Equatable {
    public let isOn: Bool
    /// When the fireplace was switched on; `nil` while it is off.
    public let since: Date?
    /// When the server asks "Ist der Kamin noch an?" (or asked, while ``isAsking``); `nil` while it is off.
    public let asksAt: Date?
    /// Whether the question is open: the Live Activity waits for an answer.
    public let isAsking: Bool
    /// When the server ends the fireplace by itself if nobody answers: `Fireplace.answerTimeout` after ``asksAt``;
    /// `nil` while it is off.
    public let endsAt: Date?

    /// - Parameters:
    ///   - asksAt: The question the server named; `nil` derives it from `since` and `Fireplace.maxDuration`.
    ///   - endsAt: The end the server named; `nil` derives it from `asksAt` and `Fireplace.answerTimeout`.
    public init(isOn: Bool, since: Date? = nil, asksAt: Date? = nil, isAsking: Bool = false, endsAt: Date? = nil) {
        self.isOn = isOn
        self.since = since
        let asksAt = asksAt ?? since.map { $0.addingTimeInterval(Fireplace.maxDuration) }
        self.asksAt = asksAt
        self.isAsking = isAsking
        self.endsAt = endsAt ?? asksAt.map { $0.addingTimeInterval(Fireplace.answerTimeout) }
    }

    public static let off = FireplaceState(isOn: false)
}

/// A room with a fireplace (glossary: Kamin): the configuration names it, the server keeps no fixed one. Any number of
/// fireplaces may exist; each is a room whose `fireplaceState` and `fireplaceQuestion` properties the server owns.
public struct FireplaceRoom: Codable, Sendable, Hashable {
    public let home: HomeName
    public let room: RoomName

    public init(home: HomeName, room: RoomName) {
        self.home = home
        self.room = room
    }

    /// The query for whether this fireplace burns: `Zuhause | Raum | fireplaceState`.
    public var stateQuery: FunctionQuery { FunctionQuery(home: home, room: room, kind: .fireplaceState) }
    /// The query for the open question of this fireplace: `Zuhause | Raum | fireplaceQuestion`.
    public var questionQuery: FunctionQuery { FunctionQuery(home: home, room: room, kind: .fireplaceQuestion) }
}

/// The fireplace mode: a `fireplaceState` property of the room with the fireplace (on = burning), set from the FlowKit
/// Controller app (the Heizung tab, the push action "Kamin an?" and the answer "Nein" of the question) with origin `app`,
/// and ended by `FireplaceTimeout` with origin `server` when nobody answers the question. Rooms read it like a window
/// contact (`RoomContact.fireplace`); a change reaches them as an ordinary `HomeEvent.change`.
///
/// The question "Ist der Kamin noch an?" (glossary: fireplace question) lives in a second property of the same room,
/// `fireplaceQuestion`, a ``Deadline``: `running(until:)` names the moment of the next question after an
/// answer "Ja", `overdue(since:)` says the question is open since then. A question item older than the switch-on
/// belongs to an earlier fire and counts as none.
public enum Fireplace {
    /// The server asks whether the fireplace still burns this long after it was switched on, and again this long
    /// after each answer "Ja".
    public static let maxDuration: TimeInterval = 2 * 3600
    /// Without an answer the server switches the fireplace off this long after it asked.
    public static let answerTimeout: TimeInterval = 30 * 60

    /// Category of the push "Kamin an?"; the app registers its action under this name.
    public static let notificationCategory = "FIREPLACE_ASK"
    /// The action of that category that switches the fireplace on.
    public static let switchOnActionId = "FIREPLACE_ON"
    /// Collapse id of the reminder "Kamin an?" of a fireplace; apart from `notificationId` so the end push does not count
    /// against its rate limit. It ends in the name of the home and the room, so the app knows which fireplace the action of
    /// the push switches on.
    public static func reminderNotificationId(for room: FireplaceRoom) -> String { "fireplace-reminder|\(room.home.name)|\(room.room.name)" }
    /// Collapse id of the fireplace pushes of a fireplace, so a newer one replaces an older.
    public static func notificationId(for room: FireplaceRoom) -> String { "fireplace|\(room.home.name)|\(room.room.name)" }
    /// The prefix of every reminder id: the app finds the fireplace an action belongs to behind it.
    public static let reminderNotificationPrefix = "fireplace-reminder|"

    /// The state of every fireplace from the server's memory, by the room it burns in; it does not depend on HomeKit: a
    /// degraded HomeKit stops the radiator writes, not the fire. A room that never reported has no entry (it is off).
    public static func states(with homeManager: HomeManagable) async -> [RoomID: FireplaceState] {
        let items = await homeManager.states(of: .fireplaceState)
        let questions = await homeManager.states(of: .fireplaceQuestion)
        return states(of: items, questions: questions)
    }

    /// The state of one fireplace from the server's memory; off while it never reported.
    public static func state(of room: RoomID, with homeManager: HomeManagable) async -> FireplaceState {
        let item = await homeManager.currentEntity(with: PropertyKey(room: room, type: .fireplaceState))
        let question = await homeManager.currentEntity(with: PropertyKey(room: room, type: .fireplaceQuestion))
        return state(of: item, question: question)
    }

    /// The state of every fireplace from the stored values, for the API (no running core needed).
    public static func states(from storage: any StorageRepository) async throws -> [RoomID: FireplaceState] {
        states(of: try await storage.getAllCurrent(of: .fireplaceState), questions: try await storage.getAllCurrent(of: .fireplaceQuestion))
    }

    private static func states(of items: [EntityStorageItem], questions: [EntityStorageItem]) -> [RoomID: FireplaceState] {
        var result: [RoomID: FireplaceState] = [:]
        for item in items {
            guard case .room(let room) = item.key.owner else { continue }
            result[room] = state(of: item, question: questions.first { $0.key.owner == item.key.owner })
        }
        return result
    }

    public static func state(of item: EntityStorageItem?, question: EntityStorageItem? = nil) -> FireplaceState {
        guard let item, item.isFireplaceOn == true else { return .off }
        // A question of an earlier fire does not count: the fire started after it.
        guard let question, question.timestamp >= item.timestamp, let deadline = question.deadline else {
            return FireplaceState(isOn: true, since: item.timestamp)
        }
        switch deadline {
        case .none:
            return FireplaceState(isOn: true, since: item.timestamp)
        case .running(let until):
            return FireplaceState(isOn: true, since: item.timestamp, asksAt: until)
        case .overdue(let since):
            return FireplaceState(isOn: true, since: item.timestamp, asksAt: since, isAsking: true)
        }
    }
}
