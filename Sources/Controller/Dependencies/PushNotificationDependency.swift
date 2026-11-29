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
}

// MARK: - Dependency Key Implementation

extension PushNotificationDependency: TestDependencyKey {
    /// Every call that a test did not override reports an issue.
    static let testValue = Self()

    static let previewValue = Self(
        requestAuthorization: { },
        isAuthorized: { false },
        registerForRemoteNotifications: { },
        clearDeliveredNotifications: { }
    )
}

#if os(iOS)
import UIKit
import UserNotifications

extension PushNotificationDependency: DependencyKey {
    static let liveValue: Self = {
        return Self(
            requestAuthorization: {
                try await UNUserNotificationCenter.current().requestAuthorization(options: [.provisional])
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
        clearDeliveredNotifications: { }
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
