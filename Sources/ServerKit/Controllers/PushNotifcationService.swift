//
//  PushNotifcationService.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 04.03.25.
//

@preconcurrency import APNSCore
import Fluent
import Foundation
import HAModels
import Shared
import VaporAPNS

actor PushNotifcationService: NotificationSender {
    private static let logger = Logger(label: "PushNotifcationService")

    /// Resolved per query, see `EntityStorageDbRepository.database`.
    let database: @Sendable () -> any Database
    let apnsClient: any APNSClientProtocol & Sendable
    let notificationTopic: String
    /// The deadline of every single request to Apple, well below the delivery queue's 30 seconds for a whole send.
    let requestTimeout: Duration

    static let defaultRequestTimeout: Duration = .seconds(10)

    /// The final content state of every activity type whose activities were ended last (`endAllLiveActivities`) and have
    /// not been started again since. An update token that registers for such a type belongs to an activity that
    /// started after the end reached nobody: it is ended at once. A type that is not in here is running or unknown
    /// (after a server restart nothing is known), and its tokens are left alone.
    private var endedActivities: [String: any Encodable & Sendable] = [:]

    /// Per activity type the devices that got a push-to-start and whose app has not answered since. Such a device
    /// gets no second start: its activity is on the way (the update token needs a round trip through the app), or the
    /// app was not woken and every further start would put one more activity on the Lock Screen, none of which the
    /// server can update or end. The app frees its device when it registers the update token
    /// (`liveActivityUpdateTokenRegistered`) or reports its running activities (`liveActivityTokensSynced`, on every
    /// start and return to the foreground); the end of the type's activities does not, it reaches update tokens only.
    /// Kept in memory: after a server restart such a device can get one more start.
    private var startedDevices: [String: Set<String>] = [:]

    init(database: @escaping @Sendable () -> any Database,
         apnsClient: any APNSClientProtocol & Sendable,
         notificationTopic: String,
         requestTimeout: Duration = PushNotifcationService.defaultRequestTimeout) {
        self.database = database
        self.apnsClient = apnsClient
        self.notificationTopic = notificationTopic
        self.requestTimeout = requestTimeout
    }

    private struct RequestTimeout: Error, LocalizedError {
        var errorDescription: String? { "The request to Apple took too long" }
    }

    /// Runs one request to Apple against its own deadline; a request that ignores cancellation cannot hold the loop back.
    private func withDeadline<T: Sendable>(_ operation: @escaping @Sendable (any APNSClientProtocol & Sendable) async throws -> T) async throws -> T {
        let client = apnsClient
        return try await raceTimeout(requestTimeout, timeoutError: { RequestTimeout() }, operation: { try await operation(client) })
    }

    /// A send that failed for a reason other than cancellation: a token Apple rejected for good is deleted, any other
    /// failure is temporary and keeps it.
    private func handleSendFailure(_ error: any Error, of deviceToken: DeviceToken, context: String) async {
        var metadata: Logger.Metadata = ["context": "\(context)", "device": "\(deviceToken.deviceName)",
                                         "tokenType": "\(deviceToken.tokenType)", "error": "\(error.localizedDescription)"]
        if let reason = (error as? APNSError)?.reason?.reason {
            metadata["reason"] = "\(reason)"
        }
        if Self.isPermanentRejection(error) {
            Self.logger.warning("Apple rejected the push token, deleting it", metadata: metadata)
            await deleteToken(deviceToken.tokenString, context: context, deviceName: deviceToken.deviceName)
        } else {
            Self.logger.warning("Failed to send the push, keeping the token", metadata: metadata)
        }
    }

    /// Whether Apple rejected the device token for good: the token is of no use any more.
    /// Every other failure (network, timeout, 429, 5xx, provider token) is temporary.
    private static func isPermanentRejection(_ error: any Error) -> Bool {
        guard let reason = (error as? APNSError)?.reason?.reason else { return false }
        return ["BadDeviceToken", "DeviceTokenNotForTopic", "Unregistered", "ExpiredToken"].contains(reason)
    }

    /// Apple rejects an `apns-collapse-id` of more than 64 bytes (BadCollapseId).
    static let maxCollapseIDBytes = 64

    /// The ID itself while it fits, else a stable short form: "h-" and the 64-bit FNV-1a hash of its UTF-8 bytes in hex.
    static func collapseID(for id: String) -> String {
        guard id.utf8.count > maxCollapseIDBytes else { return id }
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in id.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100000001b3
        }
        return "h-" + String(hash, radix: 16)
    }

    private func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || Task.isCancelled
    }

    private func deleteToken(_ tokenString: String, context: String, deviceName: String) async {
        do {
            try await DeviceToken.query(on: database())
                .filter(\.$tokenString == tokenString)
                .delete()
        } catch {
            Self.logger.error("Failed to delete device token", metadata: ["context": "\(context)", "device": "\(deviceName)", "error": "\(error)"])
        }
    }

    func sendNotification(title: String, message: String, id: String, category: String?, interruptionLevel: InterruptionLevel?) async throws {
        try await sendAlert(title: title, message: message, id: id, category: category, interruptionLevel: interruptionLevel)
    }

    /// The payload of a retract: the app removes the delivered notifications that carry this identifier or thread identifier,
    /// the `id` as it was handed over (the collapse ID may be a hash of it).
    private struct RetractPayload: Encodable, Sendable {
        let retractNotificationId: String
        let retractThreadId: String
    }

    func retractNotification(id: String) async throws {
        let deviceTokens = try await DeviceToken
            .query(on: database())
            .filter(\.$tokenType == "pushNotification")
            .all()
        // A silent background push: no alert, delivered at the system's discretion (priority 5, which Apple requires).
        let notification = APNSBackgroundNotification(expiration: .immediately,
                                                      topic: notificationTopic,
                                                      payload: RetractPayload(retractNotificationId: id, retractThreadId: id))
        for deviceToken in deviceTokens {
            do {
                try await withDeadline { client in
                    try await client.sendBackgroundNotification(notification, deviceToken: deviceToken.tokenString)
                }
            } catch {
                if isCancellation(error) { throw CancellationError() }
                await handleSendFailure(error, of: deviceToken, context: "retractNotification")
            }
        }
    }

    // MARK: - Private

    private func sendAlert(title: String, message: String, id: String?, category: String? = nil, interruptionLevel: InterruptionLevel? = nil) async throws {
        let deviceTokens =
            try await DeviceToken
            .query(on: database())
            .filter(\.$tokenType == "pushNotification")
            .all()

        var notification = APNSAlertNotification(
            alert: .init(title: .raw(title), body: .raw(message)),
            expiration: .none,
            priority: .immediately,
            topic: notificationTopic
        )

        notification.category = category

        if let interruptionLevel {
            // Never critical: silent mode stays in charge.
            switch interruptionLevel {
            case .passive:
                notification.interruptionLevel = .passive
                notification.priority = .consideringDevicePower
            case .active:
                notification.interruptionLevel = .active
                notification.sound = .default
            case .timeSensitive:
                notification.interruptionLevel = .timeSensitive
                notification.relevanceScore = 1.0
                notification.sound = .default
            }
        }

        if let id {
            notification.collapseID = Self.collapseID(for: id)
            notification.threadID = id
        }

        for deviceToken in deviceTokens {
            do {
                let notification = notification
                try await withDeadline { client in
                    try await client.sendAlertNotification(notification, deviceToken: deviceToken.tokenString)
                }
            } catch {
                // A cancelled send says nothing about the token and ends the loop: the next sends would only fail too.
                if isCancellation(error) { throw CancellationError() }
                await handleSendFailure(error, of: deviceToken, context: "sendAlert")
            }
        }
    }

    func startOrUpdateLiveActivity<ContentState: Encodable & Sendable>(contentState: ContentState,
                                                                       activityName: String,
                                                                       options: LiveActivityOptions) async {
        Self.logger.debug("Start or update live activity")
        endedActivities[activityName] = nil
        let priority = APNSPriority(options.priority)
        let staleDate = options.staleDate.map { Int($0.timeIntervalSince1970) }
        let alert = options.alert.map(APNSAlertNotificationContent.init)

        do {
            let allDeviceTokens =
            try await DeviceToken
                .query(on: database())
                .filter(\.$tokenType != "pushNotification")
                .all()

            Self.logger.debug("Found tokens \(allDeviceTokens.count)")

            var deviceTokens: [DeviceToken] = []
            var expiredCount = 0
            for token in allDeviceTokens {
                if token.tokenType == "liveActivityUpdate",
                   let date = token.updatedAt ?? token.createdAt,
                   date < Date().addingTimeInterval(-1 * Duration.hours(4).timeInterval),
                   let tokenId = token.id {

                    // delete liveActivityUpdate tokens that are older than 4 hours
                    try await DeviceToken
                        .query(on: database())
                        .filter(\.$id == tokenId)
                        .delete()
                    expiredCount += 1

                } else {
                    deviceTokens.append(token)
                }
            }
            if expiredCount > 0 {
                Self.logger.info("Deleted \(expiredCount) expired liveActivityUpdate token(s)")
            }

            let deviceMap = Dictionary(grouping: deviceTokens, by: { $0.deviceName })
            Self.logger.info("Processing \(deviceMap.count) device(s) with \(deviceTokens.count) token(s)")
            // One start per token string: a reinstalled app registers under a new device name, and the row of the old
            // name can hold the same token, which is the same phone.
            var usedStartTokens: Set<String> = []
            for tokens in deviceMap.values {
                var usedToken: DeviceToken?
                do {
                    if let updateToken = tokens.first(where: {
                        $0.tokenType == "liveActivityUpdate" && $0.activityType == activityName
                    }) {
                        Self.logger.info("Update LiveActivity (on: \(updateToken.deviceName)): \(contentState)")
                        let notification = APNSLiveActivityNotification<ContentState>(
                            expiration: .none,
                            priority: priority,
                            appID: notificationTopic,
                            contentState: contentState,
                            event: .update,
                            alert: alert,
                            timestamp: Int(Date().timeIntervalSince1970),
                            staleDate: staleDate)

                        // if an update token was found, we assume a live activity was found, so we use this token
                        usedToken = updateToken
                        let response = try await withDeadline { client in
                            try await client.sendLiveActivityNotification(notification, deviceToken: updateToken.tokenString)
                        }
                        Self.logger.debug("Received send live activity response: \(response)")

                    } else if let startToken = tokens.first(where: {
                        // A push-to-start token belongs to one activity type; a token of an app that did not name it is the window's.
                        $0.tokenType == "liveActivityStart" && $0.startActivityType == activityName
                    }) {
                        guard startedDevices[activityName]?.contains(startToken.deviceName) != true else {
                            Self.logger.info("Skipping the start of '\(activityName)' on \(startToken.deviceName): started before, its app has not answered yet")
                            continue
                        }
                        guard usedStartTokens.insert(startToken.tokenString).inserted else {
                            Self.logger.info("Skipping the start of '\(activityName)' on \(startToken.deviceName): another device name holds the same start token")
                            continue
                        }
                        Self.logger.info("Starting LiveActivity (on: \(startToken.deviceName)) with attributesType '\(activityName)': \(contentState)")
                        // alert with non-empty title/body is required for push-to-start Live Activities
                        // to be displayed on the device. Omitting or using an empty
                        // APNSAlertNotificationContent() causes iOS to silently drop the notification
                        // and the Live Activity will never appear.
                        // Without an alert in the options no sound is set, so the start is silent (no ring,
                        // no vibration); the priority comes from the options.
                        let notification = APNSStartLiveActivityNotification<ContentState, ContentState>(
                            expiration: .none,
                            priority: priority,
                            appID: notificationTopic,
                            contentState: contentState,
                            timestamp: Int(Date().timeIntervalSince1970),
                            staleDate: staleDate,
                            attributes: contentState,
                            attributesType: activityName,
                            alert: alert ?? APNSAlertNotificationContent(
                                title: .raw("empty"),
                                body: .raw("empty"),
                                sound: nil))

                        // start a new live activity
                        usedToken = startToken
                        try await withDeadline { client in
                            try await client.sendStartLiveActivityNotification(notification, deviceToken: startToken.tokenString)
                        }
                        Self.logger.info("Successfully sent start live activity notification to \(startToken.deviceName)")

                        // The start token stays: iOS keeps a push-to-start token valid after it was used, and it is the
                        // same token for every activity type of the app. Deleting it left the server without any way to
                        // start an activity (of any type) until the app ran again and registered it once more, which it
                        // does not when the start never reached the device or the system did not wake the app.
                        // A second start before the app answers is held back by `startedDevices` instead.
                        startedDevices[activityName, default: []].insert(startToken.deviceName)
                    } else {
                        Self.logger.error("[startOrUpdateLiveActivity] No start or update token found for device")
                    }
                } catch where isCancellation(error) {
                    // CancellationError is expected when rapid window state changes occur.
                    // The automation task gets cancelled when a newer event arrives, which is
                    // correct behavior - we want to send the most recent state, not stale data.
                    // Nothing is deleted and the remaining devices are not tried: their sends would fail too.
                    Self.logger.info(
                        "[startOrUpdateLiveActivity] Cancelled for \(usedToken?.deviceName ?? "") (superseded by newer state)"
                    )
                    return
                } catch {
                    if let apnsError = error as? APNSError,
                        let id = apnsError.apnsUniqueID {
                        Self.logger.error(
                            "[startOrUpdateLiveActivity] Error sending push notification apnsUniqueID: \(id.uuidString)"
                        )
                    }
                    Self.logger.warning(
                        "[startOrUpdateLiveActivity] Failed to send live activity push notification to \(usedToken?.deviceName ?? "") [\(usedToken?.tokenType ?? "")]: \(error.localizedDescription)"
                    )
                    if let usedToken, Self.isPermanentRejection(error) {
                        await deleteToken(usedToken.tokenString, context: "startOrUpdateLiveActivity", deviceName: usedToken.deviceName)
                    }
                }
            }

        } catch {
            Self.logger.critical(
                "Failed to fetch push devices in startOrUpdateOpenWindowActivities: \(error)")
        }
    }

    func endAllLiveActivities<ContentState: Encodable & Sendable>(ofActivityType activityType: String,
                                                                  finalContentState: ContentState) async {
        endedActivities[activityType] = finalContentState
        do {
            // Only the update tokens: the push-to-start tokens carry the activity type as well and must stay.
            let deviceTokens = try await DeviceToken
                .query(on: database())
                .filter(\.$tokenType == "liveActivityUpdate")
                .filter(\.$activityType == activityType)
                .all()

            for deviceToken in deviceTokens {
                do {
                    try await sendEnd(finalContentState, to: deviceToken, context: "endAllLiveActivities")
                } catch {
                    // A cancelled end says nothing about the tokens and ends the loop.
                    if isCancellation(error) {
                        Self.logger.info("[endAllLiveActivities] Cancelled, keeping the remaining update tokens")
                        return
                    }
                    if let apnsError = error as? APNSError,
                        let id = apnsError.apnsUniqueID {
                        Self.logger.error(
                            "[endAllLiveActivities] Error sending push notification apnsUniqueID: \(id.uuidString)"
                        )
                    }
                    await handleSendFailure(error, of: deviceToken, context: "endAllLiveActivities")
                }
            }
        } catch {
            Self.logger.critical("Failed to fetch push devices: \(error)")
        }
    }

    /// Sends the `end` of a Live Activity to one update token; Apple accepted it: the token has done its job and is deleted.
    private func sendEnd<ContentState: Encodable & Sendable>(_ finalContentState: ContentState,
                                                             to deviceToken: DeviceToken,
                                                             context: String) async throws {
        let notification = APNSLiveActivityNotification<ContentState>(
            expiration: .immediately,
            priority: .immediately,
            appID: notificationTopic,
            contentState: finalContentState,
            event: .end,
            timestamp: Int(Date().timeIntervalSince1970),
            dismissalDate: .immediately)
        Self.logger.info("Sending live activity notification \(notification)")
        let response = try await withDeadline { client in
            try await client.sendLiveActivityNotification(notification, deviceToken: deviceToken.tokenString)
        }
        Self.logger.debug("Received send live activity response: \(response)")
        await deleteToken(deviceToken.tokenString, context: context, deviceName: deviceToken.deviceName)
    }

    /// An update token of a Live Activity that registered at the server. When the activities of its type were ended
    /// since the last start, the activity started while the end went out (a window that flapped open and closed) and
    /// the end missed it: end it now and drop the token, else the app is never told and later starts become updates
    /// of a dead activity. Does nothing while the type is running or unknown (server restart).
    func liveActivityUpdateTokenRegistered(_ deviceToken: DeviceToken) async {
        guard deviceToken.tokenType == "liveActivityUpdate",
              let activityType = deviceToken.activityType else { return }
        // The started activity has its update token: from now on the device is updated, and started again once the token is gone.
        startedDevices[activityType]?.remove(deviceToken.deviceName)
        guard let finalContentState = endedActivities[activityType] else { return }
        Self.logger.info("Ending the late live activity of \(deviceToken.deviceName) (\(activityType))")
        do {
            try await sendEnd(finalContentState, to: deviceToken, context: "liveActivityUpdateTokenRegistered")
        } catch {
            if isCancellation(error) { return }
            await handleSendFailure(error, of: deviceToken, context: "liveActivityUpdateTokenRegistered")
        }
    }

    /// The app of `deviceName` reported the running activities of `activityType`: it runs and takes care of whatever a
    /// push-to-start left on the device, so the next delivery may start an activity there again.
    func liveActivityTokensSynced(deviceName: String, activityType: String) {
        startedDevices[activityType]?.remove(deviceName)
    }

    /// Tokens registered or changed within this window are never deleted by a sync, see `syncLiveActivityUpdateTokens`.
    static let syncGracePeriod: Duration = .seconds(120)

    /// Deletes the `liveActivityUpdate` tokens of `deviceName` and `activityType` that are not in `reportedTokens`: the
    /// activity ended while the app was suspended or killed and could not unregister the token. Without this the server
    /// keeps updating the dead activity (Apple still answers 200) and never sends a push-to-start.
    ///
    /// A token younger than `syncGracePeriod` stays: the app enumerates its activities at one moment and the server
    /// registers tokens at another, so an activity that was just started by push may already have its token on the
    /// server but not yet in the app's report (or the report was taken before the token arrived). Such a token is
    /// judged by the next sync. Start tokens, push notification tokens, other devices and other activity types are never touched.
    /// - Returns: The number of deleted tokens.
    @discardableResult
    static func syncLiveActivityUpdateTokens(on database: any Database,
                                             deviceName: String,
                                             activityType: String,
                                             reportedTokens: [String],
                                             now: Date = Date()) async throws -> Int {
        let reported = Set(reportedTokens)
        let cutoff = now.addingTimeInterval(-syncGracePeriod.timeInterval)
        let stored = try await DeviceToken.query(on: database)
            .filter(\.$tokenType == "liveActivityUpdate")
            .filter(\.$deviceName == deviceName)
            .filter(\.$activityType == activityType)
            .all()
        let stale = stored.filter { token in
            // The query already narrowed these down; checked again because a delete must never reach another device or type.
            guard token.tokenType == "liveActivityUpdate", token.deviceName == deviceName, token.activityType == activityType else { return false }
            guard !reported.contains(token.tokenString) else { return false }
            guard let changed = token.updatedAt ?? token.createdAt else { return true }
            return changed < cutoff
        }
        let ids = stale.compactMap(\.id)
        guard !ids.isEmpty else { return 0 }
        try await DeviceToken.query(on: database)
            .filter(\.$tokenType == "liveActivityUpdate")
            .filter(\.$id ~~ ids)
            .delete()
        logger.info("Deleted \(ids.count) stale liveActivityUpdate token(s)",
                    metadata: ["device": "\(deviceName)", "activityType": "\(activityType)",
                               "tokens": "\(stale.map { String($0.tokenString.prefix(8)) })"])
        return ids.count
    }

    /// Removes the update token of a Live Activity that ended on the device (the app calls this, the server needs no end push).
    func deleteLiveActivityUpdateToken(tokenString: String) async {
        do {
            try await DeviceToken.query(on: database())
                .filter(\.$tokenType == "liveActivityUpdate")
                .filter(\.$tokenString == tokenString)
                .delete()
        } catch {
            Self.logger.error("Failed to delete the update token", metadata: ["error": "\(error)"])
        }
    }
}

private extension APNSPriority {
    init(_ priority: LiveActivityOptions.Priority) {
        switch priority {
        case .low: self = .consideringDevicePower
        case .high: self = .immediately
        }
    }
}

private extension APNSAlertNotificationContent {
    /// A Live Activity alert that expands the Dynamic Island and plays the default sound.
    init(_ alert: LiveActivityOptions.Alert) {
        self.init(title: .raw(alert.title), body: .raw(alert.body), sound: .default)
    }
}
