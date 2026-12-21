//
//  DashboardHomeTiles.swift
//  ControllerFeatures
//
//  The tiles that show what the other tabs hold: windows, heating rooms, fireplace, automation runs and the condition
//

import HAModels
import SwiftUI

struct WindowsTile: View {
    /// `nil` before the first answer.
    let content: WindowContentState?
    let isOutdated: Bool
    let link: DashboardLink

    var body: some View {
        DashboardTile(title: String(localized: "Open Windows", bundle: .module), isOutdated: isOutdated, link: link) {
            if let content {
                if content.windows.isEmpty {
                    Label(String(localized: "All windows closed", bundle: .module), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.primary, .green)
                }
                ForEach(content.windows.prefix(5)) { window in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "\(window.name) (\(window.room))")
                        Text("Open for \(Text(window.opened, style: .relative))", bundle: .module)
                            .font(.subheadline)
                            .foregroundStyle(Date() <= window.closeBy ? Color.secondary : Color.red)
                    }
                    .accessibilityElement(children: .combine)
                }
                if content.openCount > 5 {
                    Text("+\(content.openCount - 5) more open", bundle: .module)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else {
                DashboardNoValue(isLoading: !isOutdated)
            }
        }
    }
}

struct HeatingRoomsTile: View {
    let rooms: [HeatingOverviewRoom]
    let hasLoaded: Bool
    let isOutdated: Bool
    let link: DashboardLink
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        DashboardTile(title: String(localized: "Heating", bundle: .module), isOutdated: isOutdated, link: link) {
            if rooms.isEmpty {
                DashboardNoValue(isLoading: !hasLoaded && !isOutdated)
            } else {
                Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow {
                        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                        Text("Actual", bundle: .module)
                        Text("Plan", bundle: .module)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                    ForEach(rooms) { room in
                        row(room)
                    }
                }
            }
        }
    }

    private func row(_ room: HeatingOverviewRoom) -> some View {
        GridRow {
            Text(room.name)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("\(room.name): \(spoken(room))")
            Text(degrees(room.ist))
                .fontWeight(.semibold)
                .foregroundStyle(color(room))
                .accessibilityHidden(true)
            Text(degrees(room.sollPlan))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .monospacedDigit()
    }

    private func degrees(_ value: Double?) -> String {
        value.map { HeatingFormat.degrees($0, locale: locale) } ?? "–"
    }

    private func spoken(_ room: HeatingOverviewRoom) -> String {
        String(localized: "Actual \(degrees(room.ist)) · Plan \(degrees(room.sollPlan))", bundle: .module)
    }

    /// Blue too cold, orange too warm like the bars of the Heizung tab; grey text would read as disabled.
    private func color(_ room: HeatingOverviewRoom) -> Color {
        guard let comfort = room.comfort, comfort != .ok else { return .primary }
        return HeatingPalette.color(comfort, scheme: scheme)
    }
}

struct FireplaceTile: View {
    let fireplaces: [FireplaceInfo]
    let link: DashboardLink
    let toggle: (RoomID, Bool) -> Void

    var body: some View {
        DashboardTile(title: String(localized: "Fireplace", bundle: .module), link: link) {
            ForEach(fireplaces) { fireplace in
                Toggle(isOn: Binding(get: { fireplace.state.isOn }, set: { toggle(fireplace.roomID, $0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(fireplace.roomName, systemImage: fireplace.state.isOn ? "flame.fill" : "flame")
                            .foregroundStyle(fireplace.state.isOn ? Color.orange : Color.primary)
                        // The hours until the question run down while the page stays open.
                        TimelineView(.everyMinute) { context in
                            if let hint = HeatingFormat.fireplaceHint(fireplace.state, now: context.date) {
                                Text(hint)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }
}

struct RunsTile: View {
    /// Newest first.
    let runs: [AutomationRun]
    let hasLoaded: Bool
    let isOutdated: Bool
    let link: DashboardLink

    var body: some View {
        DashboardTile(title: String(localized: "Recent Runs", bundle: .module), isOutdated: isOutdated, link: link) {
            if !runs.isEmpty {
                ForEach(runs.prefix(4)) { run in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(run.startedAt, format: .dateTime.hour().minute())
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text(run.automationName)
                        Spacer(minLength: 8)
                        StatusLabel(outcome: run.outcome)
                    }
                    .accessibilityElement(children: .combine)
                }
            } else if hasLoaded {
                Text("No runs in the last 24 hours.", bundle: .module)
                    .foregroundStyle(.secondary)
            } else {
                DashboardNoValue(isLoading: !isOutdated)
            }
        }
    }
}

struct ConditionTile: View {
    let lines: [DashboardCondition]
    /// Why a part of the page is outdated.
    let error: String?
    let link: DashboardLink

    var body: some View {
        DashboardTile(title: String(localized: "Condition", bundle: .module), link: link) {
            if lines.isEmpty {
                DashboardNoValue(isLoading: true)
            }
            ForEach(lines) { line in
                Label {
                    Text(line.text)
                } icon: {
                    Image(systemName: line.symbolName)
                        .foregroundStyle(line.tint)
                }
            }
            if let error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Previews

#Preview("Windows, heating and fireplace") {
    let link = DashboardLink(tab: .heating) {}
    ScrollView {
        VStack(spacing: 16) {
            WindowsTile(content: .empty, isOutdated: false, link: link)
            HeatingRoomsTile(rooms: HeatingFeature.sorted(HeatingPreviewData.overviewRooms), hasLoaded: true, isOutdated: false, link: link)
            FireplaceTile(fireplaces: DashboardPreviewData.fireplaces, link: link) { _, _ in }
        }
        .padding(16)
    }
    .background(HeatingPalette.screen)
}

#Preview("Runs and condition") {
    let link = DashboardLink(tab: .settings) {}
    VStack(spacing: 16) {
        RunsTile(runs: [], hasLoaded: true, isOutdated: false, link: link)
        ConditionTile(lines: DashboardCondition.lines(status: StatusPreviewData.status,
                                                      isUnreachable: false,
                                                      incompleteConfig: nil,
                                                      devices: DevicePreviewData.devices,
                                                      batteryThreshold: 30),
                      error: nil,
                      link: link)
    }
    .padding(16)
    .background(HeatingPalette.screen)
}
