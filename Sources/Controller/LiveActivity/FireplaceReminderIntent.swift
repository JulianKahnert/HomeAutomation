//
//  FireplaceReminderIntent.swift
//  ControllerFeatures
//

import AppIntents
import Dependencies
import Foundation
import HAModels
import Logging
import ServerClient

#if os(iOS)
private let logger = Logger(label: "FireplaceReminderIntent")

/// The buttons "Ja, ist an" and "Nein" of the fireplace reminder. "Ja" switches the fireplace on through the server,
/// "Nein" changes nothing; either way the server ends the reminder on every device.
public struct AnswerFireplaceReminderIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Kamin-Erinnerung beantworten"
    public static let isDiscoverable = false

    @Parameter(title: "Raum")
    public var roomId: String

    @Parameter(title: "Kamin an")
    public var isOn: Bool

    public init() {}

    public init(roomId: String, isOn: Bool) {
        self.roomId = roomId
        self.isOn = isOn
    }

    public func perform() async throws -> some IntentResult {
        try await FireplaceReminderAnswerer().answer(roomId: roomId, isOn: isOn)
        return .result()
    }
}

/// A type of its own, because a local `@Dependency` inside `perform()` crashes the compiler's diagnostics.
private struct FireplaceReminderAnswerer {
    @Dependency(\.serverClient) var serverClient
    @Dependency(\.liveActivity) var liveActivity

    func answer(roomId: String, isOn: Bool) async throws {
        guard let id = UUID(uuidString: roomId) else { throw ServerClientError.unexpected(status: 0) }
        do {
            if isOn {
                logger.info("Switching the fireplace on from the reminder")
                _ = try await serverClient.setFireplace(RoomID(id), true)
            } else {
                logger.info("Dismissing the fireplace reminder")
                try await serverClient.dismissFireplaceReminder(RoomID(id))
            }
        } catch {
            // The reminder stays, so the resident can answer again.
            logger.error("Failed to answer the fireplace reminder", metadata: ["isOn": "\(isOn)", "error": "\(error)"])
            throw error
        }
        // The server ends it everywhere; ending it here as well removes it before that push arrives.
        await liveActivity.endFireplaceQuestion()
    }
}
#endif
