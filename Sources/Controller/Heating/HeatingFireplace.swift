//
//  HeatingFireplace.swift
//  ControllerFeatures
//
//  The fireplace switch of the Heizung tab: the toolbar button (variant H-D of the fireplace prototype),
//  the subtitle under the title and the notification category of the push "Kamin an?"
//

import Foundation
import HAModels
import SwiftUI
import UserNotifications

extension HeatingFormat {
    /// "Fireplace on · asks in 1 h" while the fireplace burns, "Fireplace on · question open" while the server
    /// waits for an answer, `nil` while it is off.
    static func fireplaceHint(_ state: FireplaceState, now: Date) -> String? {
        guard state.isOn else { return nil }
        if state.isAsking { return String(localized: "Fireplace on · question open", bundle: .module) }
        guard let asksAt = state.asksAt else { return String(localized: "Fireplace on", bundle: .module) }
        let hours = asksAt.timeIntervalSince(now) / 3_600
        if hours <= 0 { return String(localized: "Fireplace on · asks soon", bundle: .module) }
        if hours < 1 { return String(localized: "Fireplace on · asks in < 1 h", bundle: .module) }
        return String(localized: "Fireplace on · asks in \(Int(hours.rounded())) h", bundle: .module)
    }
}

/// The toolbar item: a flame, filled and orange while the fireplace is on.
struct FireplaceToolbarButton: View {
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(String(localized: "Fireplace", bundle: .module), systemImage: isOn ? "flame.fill" : "flame")
                .foregroundStyle(isOn ? Color.orange : Color.primary)
        }
        .accessibilityValue(isOn ? String(localized: "on", bundle: .module) : String(localized: "off", bundle: .module))
    }
}

/// The toolbar of the fireplaces: nothing without one, the flame of the one fireplace, a menu with one entry per
/// fireplace when the configuration names several.
struct FireplaceToolbar: View {
    let fireplaces: [FireplaceInfo]
    let toggle: (FireplaceInfo) -> Void

    var body: some View {
        switch fireplaces.count {
        case 0:
            EmptyView()
        case 1:
            FireplaceToolbarButton(isOn: fireplaces[0].state.isOn) { toggle(fireplaces[0]) }
        default:
            Menu {
                ForEach(fireplaces) { fireplace in
                    Button { toggle(fireplace) } label: {
                        Label(fireplace.roomName, systemImage: fireplace.state.isOn ? "flame.fill" : "flame")
                    }
                }
            } label: {
                Label(String(localized: "Fireplace", bundle: .module), systemImage: fireplaces.contains { $0.state.isOn } ? "flame.fill" : "flame")
                    .foregroundStyle(fireplaces.contains { $0.state.isOn } ? Color.orange : Color.primary)
            }
        }
    }
}

extension View {
    /// The line under the navigation title; where the system has no subtitle (iOS before 26) it is left out.
    @ViewBuilder
    func heatingSubtitle(_ text: String) -> some View {
        #if os(iOS)
        if #available(iOS 26, *) {
            navigationSubtitle(text)
        } else {
            self
        }
        #else
        navigationSubtitle(text)
        #endif
    }
}

/// The push "Kamin an?" and its action. The server sends the category (`Fireplace.notificationCategory`);
/// the action switches the fireplace on through the server without opening the app.
enum FireplaceNotification {
    static var category: UNNotificationCategory {
        UNNotificationCategory(
            identifier: Fireplace.notificationCategory,
            actions: [UNNotificationAction(identifier: Fireplace.switchOnActionId, title: String(localized: "Turn off radiators", bundle: .module), options: [])],
            intentIdentifiers: [],
            options: []
        )
    }

    /// What the action `actionIdentifier` of a delivered notification asks for; `nil` for any other action
    /// (tapping the notification, dismissing it).
    static func requestedState(forAction actionIdentifier: String) -> Bool? {
        actionIdentifier == Fireplace.switchOnActionId ? true : nil
    }

    /// The home and room of the fireplace a reminder push belongs to, from its collapse id
    /// (`Fireplace.reminderNotificationId(for:)`); `nil` for any other id.
    static func fireplace(inNotificationId id: String) -> (home: String, room: String)? {
        guard id.hasPrefix(Fireplace.reminderNotificationPrefix) else { return nil }
        let parts = id.dropFirst(Fireplace.reminderNotificationPrefix.count).split(separator: "|", maxSplits: 1).map(String.init)
        return parts.count == 2 ? (parts[0], parts[1]) : nil
    }
}

#Preview("Fireplace button") {
    HStack(spacing: 24) {
        FireplaceToolbarButton(isOn: false) {}
        FireplaceToolbarButton(isOn: true) {}
    }
    .padding(24)
}
