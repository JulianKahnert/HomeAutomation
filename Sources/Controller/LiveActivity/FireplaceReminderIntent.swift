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
/// which then ends the reminder on every device; "Nein" changes nothing and only ends it on this device.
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
        if isOn {
            guard let id = UUID(uuidString: roomId) else { throw ServerClientError.unexpected(status: 0) }
            logger.info("Switching the fireplace on from the reminder")
            do {
                _ = try await serverClient.setFireplace(RoomID(id), true)
            } catch {
                // The reminder stays, so the resident can answer again.
                logger.error("Failed to switch the fireplace on", metadata: ["error": "\(error)"])
                throw error
            }
        }
        // The server ends it everywhere after a "Ja"; ending it here as well removes it before that push arrives.
        await liveActivity.endFireplaceQuestion()
    }
}
#endif
