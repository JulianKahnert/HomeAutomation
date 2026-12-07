//
//  HeatingFireplace.swift
//  ControllerFeatures
//
//  The fireplace switch of the Heizung tab: the toolbar button (variant H-D of the fireplace prototype),
//  the subtitle under the title.
//

import Foundation
import HAModels
import SwiftUI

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

#Preview("Fireplace button") {
    HStack(spacing: 24) {
        FireplaceToolbarButton(isOn: false) {}
        FireplaceToolbarButton(isOn: true) {}
    }
    .padding(24)
}
