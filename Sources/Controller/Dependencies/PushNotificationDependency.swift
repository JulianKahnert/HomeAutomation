//
//  PushNotificationDependency.swift
//  ControllerFeatures
//
//  Dependency wrapper for Push Notifications management
//

import Dependencies
import DependenciesMacros
import Foundation
import HAModels

// MARK: - PushNotification Dependency

@DependencyClient
struct PushNotificationDependency: Sendable {
    /// Request authorization for push notifications
    var requestAuthorization: @Sendable () async throws -> Void

    /// Whether the user already granted the notification permission (provisional counts); never asks.
    var isAuthorized: @Sendable () async -> Bool = { false }

    /// Ask iOS for a device token; it arrives in the AppDelegate.
    var registerForRemoteNotifications: @Sendable () async -> Void

    /// Clear all delivered notifications
    var clearDeliveredNotifications: @Sendable () async -> Void

    /// Removes the delivered notifications whose identifier or thread identifier is `id`: the retract of a server push.
    var removeDeliveredNotifications: @Sendable (_ id: String) async -> Void
}

// MARK: - Dependency Key Implementation

extension PushNotificationDependency: TestDependencyKey {
    /// Every call that a test did not override reports an issue.
    static let testValue = Self()

    static let previewValue = Self(
        requestAuthorization: { },
        isAuthorized: { false },
        registerForRemoteNotifications: { },
        clearDeliveredNotifications: { },
        removeDeliveredNotifications: { _ in }
    )
}

#if os(iOS)
import UIKit
import UserNotifications

extension PushNotificationDependency: DependencyKey {
    static let liveValue: Self = {
        return Self(
            requestAuthorization: {
                try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
                await UIApplication.shared.registerForRemoteNotifications()
            },
            isAuthorized: {
                let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
                return status == .authorized || status == .provisional || status == .ephemeral
            },
            registerForRemoteNotifications: {
                await UIApplication.shared.registerForRemoteNotifications()
            },
            clearDeliveredNotifications: {
                UNUserNotificationCenter.current().removeAllDeliveredNotifications()
            },
            removeDeliveredNotifications: { id in
                let center = UNUserNotificationCenter.current()
                let matching = await center.deliveredNotifications().filter {
                    $0.request.identifier == id || $0.request.content.threadIdentifier == id
                }
                center.removeDeliveredNotifications(withIdentifiers: matching.map(\.request.identifier))
            }
        )
    }()
}
#else
extension PushNotificationDependency: DependencyKey {
    static let liveValue = Self(
        requestAuthorization: { },
        isAuthorized: { false },
        registerForRemoteNotifications: { },
        clearDeliveredNotifications: { },
        removeDeliveredNotifications: { _ in }
    )
}
#endif

// MARK: - DependencyValues Extension

extension DependencyValues {
    var pushNotification: PushNotificationDependency {
        get { self[PushNotificationDependency.self] }
        set { self[PushNotificationDependency.self] = newValue }
    }
}
