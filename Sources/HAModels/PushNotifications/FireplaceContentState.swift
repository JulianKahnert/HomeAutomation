//
//  FireplaceContentState.swift
//  HAModels
//

import Foundation

/// The Live Activity data format of the fireplace question "Ist der Kamin noch an?" and the fireplace reminder
/// "Ist der Kamin an?" (glossary: fireplace question, fireplace reminder), told apart by ``kind``.
///
/// The server starts it on every device when it asks and ends it on every device once one resident answered,
/// the fireplace went off another way, or nobody answered within `Fireplace.answerTimeout`. The reminder ends on
/// every device when the fireplace is switched on, or `Fireplace.answerTimeout` after it was sent.
public struct FireplaceContentState: Hashable, Sendable {
    /// The name used in the APNS `attributes-type` field for push-to-start Live Activities.
    ///
    /// IMPORTANT: This value MUST exactly match the name of the `ActivityAttributes` struct used in the iOS app
    /// (`Sources/Controller/LiveActivity/FireplaceAttributes.swift`), or APNS drops the start silently.
    public static let activityTypeName = "FireplaceAttributes"

    /// What the Live Activity asks.
    public enum Kind: String, Hashable, Sendable, Codable {
        /// "Ist der Kamin an?": the fireplace is off, "Ja" switches it on, "Nein" only closes the reminder.
        case reminder
        /// "Ist der Kamin noch an?": the fireplace is on, "Ja" extends it, "Nein" switches it off.
        case question
    }

    /// The room with the fireplace (the id of a `RoomID`): the answer goes to the fireplace of this room.
    public let roomId: String
    /// When the fireplace was switched on.
    public let since: Date
    /// When the server switches the fireplace off if nobody answers (question), or when the reminder disappears (reminder).
    public let endsAt: Date
    /// Whether this is the reminder or the question; a state without it is a question.
    public let kind: Kind

    public init(roomId: String, since: Date, endsAt: Date, kind: Kind = .question) {
        self.roomId = roomId
        self.since = since
        self.endsAt = endsAt
        self.kind = kind
    }

    /// The content of the end update: ActivityKit decodes it, the Live Activity is gone right after.
    public static let ended = FireplaceContentState(roomId: "", since: Date(timeIntervalSince1970: 0), endsAt: Date(timeIntervalSince1970: 0))
}

extension FireplaceContentState: Codable {
    private enum CodingKeys: String, CodingKey {
        case roomId, since, endsAt, kind
    }

    // Dates travel as ISO 8601 strings, so the APNS payload decodes the same in ActivityKit whatever date
    // strategy the server's encoder uses (like `WindowContentState`).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        roomId = try container.decode(String.self, forKey: .roomId)
        since = try Self.decodeDate(forKey: .since, in: container)
        endsAt = try Self.decodeDate(forKey: .endsAt, in: container)
        // A push of an older server carries no kind: it is a question.
        kind = try container.decodeIfPresent(Kind.self, forKey: .kind) ?? .question
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(roomId, forKey: .roomId)
        try container.encode(since.ISO8601Format(), forKey: .since)
        try container.encode(endsAt.ISO8601Format(), forKey: .endsAt)
        try container.encode(kind, forKey: .kind)
    }

    private static func decodeDate(forKey key: CodingKeys, in container: KeyedDecodingContainer<CodingKeys>) throws -> Date {
        let string = try container.decode(String.self, forKey: key)
        do {
            return try Date(string, strategy: .iso8601)
        } catch {
            throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "Invalid ISO 8601 date: \(string)")
        }
    }
}
