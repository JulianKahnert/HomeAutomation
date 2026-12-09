//
//  Delivery.swift
//  HomeAutomationKit
//

import Foundation

/// One push or Live Activity update, handed to the ``HomeManagable`` through ``HomeManagable/deliver(_:)``.
///
/// The caller supplies the full content, also the empty one that ends a Live Activity; the notification
/// adapter that sends it knows no feature.
public enum Delivery: Sendable {
    /// An alert push tagged with a stable `id` (`apns-collapse-id` and thread identifier).
    /// - Parameter category: The notification category of the app, which gives the push its actions; `nil` for none.
    /// - Parameter interruptionLevel: How hard it tries to reach the user; `nil` sends the alert without a level and without sound.
    case push(title: String, message: String, id: String, category: String? = nil, interruptionLevel: InterruptionLevel? = nil)
    /// Removes the delivered notifications of this `id` from the notification centre of every device, by a silent background push.
    case retract(id: String)
    /// Starts the Live Activity or updates the running one.
    /// - Parameter id: Names the delivery so `HomeManagable.lastNotificationDate(id:)` can tell when it was sent; `nil` for none.
    case liveActivity(contentState: any Encodable & Sendable, activityName: String, options: LiveActivityOptions, id: String? = nil)
    /// Ends every running Live Activity of this type with `finalContentState`, which must decode as that type's content state.
    case endLiveActivities(activityType: String, finalContentState: any Encodable & Sendable)
}
