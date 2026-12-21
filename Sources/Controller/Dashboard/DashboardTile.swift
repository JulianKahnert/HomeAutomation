//
//  DashboardTile.swift
//  ControllerFeatures
//
//  The card every tile of the Dashboard tab is made of
//

import SwiftUI

/// The tab a tile leads to.
struct DashboardLink {
    let tab: AppFeature.Tab
    let open: () -> Void
}

struct DashboardTile<Content: View>: View {
    let title: String
    /// A short value at the trailing edge of the headline.
    var detail: String?
    /// The last reload failed: the tile keeps its old values and says so.
    var isOutdated = false
    var link: DashboardLink?
    @ViewBuilder var content: Content

    var body: some View {
        HeatingCard {
            VStack(alignment: .leading, spacing: 12) {
                if let link {
                    Button(action: link.open) {
                        // The whole line takes the tap, not only its texts.
                        headline.contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(String(localized: "Opens “\(link.tab.title)”", bundle: .module))
                } else {
                    headline
                }
                content
                if isOutdated {
                    Label(String(localized: "Not up to date", bundle: .module), systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private var headline: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if let detail {
                Text(detail)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if link != nil {
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// What a tile shows without a value: progress before the first answer, then the note that there is none.
struct DashboardNoValue: View {
    let isLoading: Bool

    var body: some View {
        if isLoading {
            ProgressView()
        } else {
            Text("no data", bundle: .module)
                .foregroundStyle(.secondary)
        }
    }
}

/// A name with its value; both wrap instead of truncating at large text sizes.
struct DashboardRow: View {
    let name: String
    let value: String

    var body: some View {
        LabeledContent {
            Text(value)
                .foregroundStyle(.primary)
                .monospacedDigit()
        } label: {
            Text(name)
        }
    }
}

#Preview {
    VStack(spacing: 16) {
        DashboardTile(title: "Heat pump", isOutdated: true) {
            DashboardRow(name: "Hot water", value: "48.0 °C")
        }
        DashboardTile(title: "Heating", detail: "6", link: DashboardLink(tab: .heating) {}) {
            DashboardNoValue(isLoading: true)
        }
    }
    .padding(16)
    .background(HeatingPalette.screen)
}
