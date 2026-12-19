//
//  LiveActivityDependency.swift
//  ControllerFeatures
//
//  Dependency wrapper for Live Activities management
//

import Dependencies
import DependenciesMacros
import Foundation
import HAModels
import Logging
import Shared

// MARK: - LiveActivity Dependency

/// The update tokens of the running Live Activities of one device, per activity type.
struct RunningUpdateTokens: Sendable, Equatable {
    /// The name the device registers its push tokens under (`PushToken.currentDeviceName`).
    var deviceName: String
    var tokensByType: [String: [String]]
}

@DependencyClient
struct LiveActivityDependency: Sendable {
    /// Start a new Live Activity with the initial content state.
    ///
    /// This intentionally does **not** end existing activities before creating a new one.
    /// Duplicate cleanup is handled by ``updateActivity`` which keeps only the most recent
    /// activity and ends all others. This separation ensures that `startActivity` remains
    /// a simple, single-responsibility operation while `updateActivity` serves as the
    /// centralized deduplication point — which is always called when window states change.
    var startActivity: @Sendable (_ contentState: WindowContentState) async throws -> Void

    /// Update the current Live Activity with a new content state
    var updateActivity: @Sendable (_ contentState: WindowContentState) async -> Void

    /// Stop the current Live Activity
    var stopActivity: @Sendable () async -> Void

    /// Observe push token updates for all activities; `onEnded` gets the update token of an activity that ended or was
    /// dismissed (by the app, by the server's push or by the user), so the server can stop updating it.
    /// Runs in the caller's structured concurrency context — cancellation propagates automatically.
    var pushTokenUpdates: @Sendable (_ onToken: @escaping @Sendable (PushToken) async -> Void,
                                     _ onEnded: @escaping @Sendable (_ tokenString: String) async -> Void) async -> Void

    /// Observe push-to-start token updates.
    /// Runs in the caller's structured concurrency context — cancellation propagates automatically.
    var pushToStartTokenUpdates: @Sendable (_ onToken: @escaping @Sendable (PushToken) async -> Void) async -> Void

    /// The update tokens of the running activities of this device, per activity type. A type appears only when the app could enumerate
    /// all of its running activities: when one of them has no push token yet, the type is left out, so the server keeps
    /// its tokens. A type without running activities maps to an empty list.
    var runningUpdateTokens: @Sendable () async -> RunningUpdateTokens = { RunningUpdateTokens(deviceName: "", tokensByType: [:]) }

    /// Check if Live Activities are currently running
    var hasActiveActivities: @Sendable () async -> Bool = { false }

    /// Ends the fireplace question on this device at once; the server ends it on the other devices.
    var endFireplaceQuestion: @Sendable () async -> Void
}

// MARK: - Dependency Key Implementation

extension LiveActivityDependency: TestDependencyKey {
    /// Every call that a test did not override reports an issue.
    static let testValue = Self()

    static let previewValue = Self(
        startActivity: { _ in },
        updateActivity: { _ in },
        stopActivity: { },
        pushTokenUpdates: { onToken, _ in
            let mockToken = PushToken(deviceName: "preview", tokenString: "1234", type: .pushNotification)
            await onToken(mockToken)
        },
        pushToStartTokenUpdates: { _ in },
        runningUpdateTokens: { RunningUpdateTokens(deviceName: "", tokensByType: [:]) },
        hasActiveActivities: { true },
        endFireplaceQuestion: { }
    )
}

#if os(iOS)
@preconcurrency import ActivityKit
import UIKit

private let logger = Logger(label: "LiveActivityDependency")

private extension Activity {
    /// Whether the activity is still shown. An ended or dismissed one can stay in `activities` for a while: it takes
    /// no update, its token is dead and it must not keep the app from starting a new one.
    var isShown: Bool { activityState == .active || activityState == .stale }
}

/// The window activities that are still shown.
private func shownWindowActivities() -> [Activity<WindowAttributes>] {
    Activity<WindowAttributes>.activities.filter { $0.isShown }
}

extension LiveActivityDependency: DependencyKey {
    static let liveValue: Self = {
        return Self(
            startActivity: { initialState in
                logger.info("Starting new Live Activity", metadata: ["openCount": "\(initialState.openCount)"])
                let activity = try Activity<WindowAttributes>.request(
                    attributes: WindowAttributes(),
                    content: .init(state: initialState, staleDate: initialState.staleDate),
                    pushType: .token
                )
                logger.info("Live Activity started", metadata: ["activityId": "\(activity.id)"])
            },
            updateActivity: { newState in
                var activities = shownWindowActivities()
                let lastActivity = activities.popLast()

                guard let lastActivity else {
                    assertionFailure("Did not find any activity")
                    logger.error("updateActivity called but no active activities found")
                    return
                }

                logger.info("Updating Live Activity", metadata: [
                    "activityId": "\(lastActivity.id)",
                    "openCount": "\(newState.openCount)",
                    "duplicateCount": "\(activities.count)"
                ])
                await lastActivity.update(.init(state: newState, staleDate: newState.staleDate))

                for activity in activities {
                    logger.info("Ending duplicate Live Activity", metadata: ["activityId": "\(activity.id)"])
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
            },
            stopActivity: {
                let activities = Activity<WindowAttributes>.activities
                logger.info("Stopping \(activities.count) Live Activity(s)")
                for activity in activities {
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
            },
            pushTokenUpdates: { onToken, onEnded in
                // Runs directly in the caller's structured concurrency context.
                // cancelInFlight: true on the TCA effect cancels this entire tree.
                await withDiscardingTaskGroup { group in
                    group.addTask { await observeUpdateTokens(of: WindowAttributes.self, activityName: WindowContentState.activityTypeName, onToken: onToken, onEnded: onEnded) }
                    group.addTask { await observeUpdateTokens(of: FireplaceAttributes.self, activityName: FireplaceContentState.activityTypeName, onToken: onToken, onEnded: onEnded) }
                }
            },
            pushToStartTokenUpdates: { onToken in
                // Runs directly in the caller's structured concurrency context. Each activity type has its own token.
                await withDiscardingTaskGroup { group in
                    group.addTask {
                        for await pushTokenData in Activity<WindowAttributes>.pushToStartTokenUpdates {
                            if Task.isCancelled { break }
                            await onToken(await startToken(pushTokenData, activityName: WindowContentState.activityTypeName))
                        }
                    }
                    group.addTask {
                        for await pushTokenData in Activity<FireplaceAttributes>.pushToStartTokenUpdates {
                            if Task.isCancelled { break }
                            await onToken(await startToken(pushTokenData, activityName: FireplaceContentState.activityTypeName))
                        }
                    }
                }
            },
            runningUpdateTokens: {
                var result: [String: [String]] = [:]
                if let tokens = runningTokens(of: WindowAttributes.self) { result[WindowContentState.activityTypeName] = tokens }
                if let tokens = runningTokens(of: FireplaceAttributes.self) { result[FireplaceContentState.activityTypeName] = tokens }
                return RunningUpdateTokens(deviceName: await PushToken.currentDeviceName, tokensByType: result)
            },
            hasActiveActivities: {
                let states = Activity<WindowAttributes>.activities.map { "\($0.id.prefix(8))=\($0.activityState)" }
                let count = shownWindowActivities().count
                logger.debug("hasActiveActivities: \(count) active", metadata: ["states": "\(states)"])
                return count > 0
            },
            endFireplaceQuestion: {
                for activity in Activity<FireplaceAttributes>.activities {
                    logger.info("Ending fireplace question", metadata: ["activityId": "\(activity.id)"])
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
            }
        )
    }()
}

/// Registers the update token of every activity of `Attributes`, the ones the server starts by push included.
/// A newer activity ends the older ones of the same type, so one per type stays.
///
/// The monitoring starts again on every return to the foreground, and `activityUpdates` hands an activity that is
/// already running only to the first observation of the process. So the running activities are observed first:
/// without that a later observation never sees them end and their update token stays on the server.
/// An activity that is listed but already ended is not observed: its token goes to `onEnded` and is never registered again.
private func observeUpdateTokens<Attributes: ActivityAttributes>(of type: Attributes.Type,
                                                                 activityName: String,
                                                                 onToken: @escaping @Sendable (PushToken) async -> Void,
                                                                 onEnded: @escaping @Sendable (String) async -> Void) async {
    await withDiscardingTaskGroup { group in
        var observed: Set<String> = []
        for activity in Activity<Attributes>.activities where observed.insert(activity.id).inserted {
            guard activity.isShown else {
                logger.info("Skipping ended activity: type=\(activityName), id=\(activity.id)")
                if let tokenString = activity.pushToken?.hexadecimalString {
                    await onEnded(tokenString)
                }
                continue
            }
            logger.info("Observing running activity: type=\(activityName), id=\(activity.id)")
            group.addTask { await observeUpdateTokens(ofActivity: activity, activityName: activityName, onToken: onToken, onEnded: onEnded) }
        }

        for await activity in Activity<Attributes>.activityUpdates {
            // The sequence does not end with the task: an observation that was replaced stops at its next element.
            if Task.isCancelled { break }
            let totalActive = Activity<Attributes>.activities.count
            logger.info("activityUpdates emitted activity: type=\(activityName), id=\(activity.id), totalActive=\(totalActive)")

            if totalActive > 1 {
                for oldActivity in Activity<Attributes>.activities where oldActivity.id != activity.id {
                    logger.info("Ending stale Live Activity: id=\(oldActivity.id)")
                    await oldActivity.end(nil, dismissalPolicy: .immediate)
                }
            }

            guard observed.insert(activity.id).inserted else { continue }
            group.addTask { await observeUpdateTokens(ofActivity: activity, activityName: activityName, onToken: onToken, onEnded: onEnded) }
        }
    }
}

/// Registers every update token of one activity and, once it ended or was dismissed, hands all of them to `onEnded`.
private func observeUpdateTokens<Attributes: ActivityAttributes>(ofActivity activity: Activity<Attributes>,
                                                                 activityName: String,
                                                                 onToken: @escaping @Sendable (PushToken) async -> Void,
                                                                 onEnded: @escaping @Sendable (String) async -> Void) async {
    // The token can change during the life of an activity: every one of them goes when it ends. The current one is
    // known at once, also when `pushTokenUpdates` does not repeat it for this observation.
    let knownTokens = LockIsolated<[String]>(activity.pushToken.map { [$0.hexadecimalString] } ?? [])
    await withDiscardingTaskGroup { activityGroup in
        activityGroup.addTask {
            for await tokenData in activity.pushTokenUpdates {
                if Task.isCancelled { break }
                // The end hands every token to `onEnded`; a registration sent now could reach the server after it.
                guard activity.isShown else { break }
                let tokenString = tokenData.hexadecimalString
                logger.info("pushTokenUpdates emitted for activity \(activity.id): token=\(String(tokenString.prefix(8)))...")
                knownTokens.withValue { if !$0.contains(tokenString) { $0.append(tokenString) } }
                let token = await PushToken(deviceName: PushToken.currentDeviceName,
                                            tokenString: tokenString,
                                            type: .liveActivityUpdate(activityName: activityName))
                await onToken(token)
            }
        }
        for await state in activity.activityStateUpdates where state == .ended || state == .dismissed {
            // A replaced observation could not send anything; the one that replaced it reports the end.
            if Task.isCancelled { break }
            let tokens = knownTokens.value
            logger.info("Live Activity \(activity.id) is \(String(describing: state)), unregistering \(tokens.count) update token(s)")
            for tokenString in tokens {
                await onEnded(tokenString)
            }
            break
        }
        // Stops the token observation of this activity.
        activityGroup.cancelAll()
    }
}

/// The update tokens of the running activities of `Attributes`, `nil` when one of them has no token yet.
private func runningTokens<Attributes: ActivityAttributes>(of type: Attributes.Type) -> [String]? {
    var tokens: [String] = []
    for activity in Activity<Attributes>.activities where activity.isShown {
        guard let data = activity.pushToken else { return nil }
        tokens.append(data.hexadecimalString)
    }
    return tokens
}

private func startToken(_ data: Data, activityName: String) async -> PushToken {
    let tokenString = data.hexadecimalString
    logger.info("pushToStartTokenUpdates emitted: type=\(activityName), token=\(String(tokenString.prefix(8)))...")
    return await PushToken(deviceName: PushToken.currentDeviceName, tokenString: tokenString, type: .liveActivityStart(activityName: activityName))
}
#else
extension LiveActivityDependency: DependencyKey {
    /// Live Activities exist on iOS only: every call does nothing.
    static let liveValue = Self(
        startActivity: { _ in },
        updateActivity: { _ in },
        stopActivity: { },
        pushTokenUpdates: { _, _ in },
        pushToStartTokenUpdates: { _ in },
        runningUpdateTokens: { RunningUpdateTokens(deviceName: "", tokensByType: [:]) },
        hasActiveActivities: { false },
        endFireplaceQuestion: { }
    )
}
#endif

// MARK: - DependencyValues Extension

extension DependencyValues {
    var liveActivity: LiveActivityDependency {
        get { self[LiveActivityDependency.self] }
        set { self[LiveActivityDependency.self] = newValue }
    }
}
