//
//  DashboardFeature.swift
//  ControllerFeatures
//
//  The Dashboard tab: the whole home on one page. The feature loads the energy part and the status and asks the app
//  to refresh what the other tabs already know; the view lays the tiles out in one to three columns.
//

import ComposableArchitecture
import Foundation
import HAModels
import ServerClient
import SwiftUI

@Reducer
struct DashboardFeature: Sendable {

    /// The energy part and the heating overview read months and days of history: at most this often.
    static let historyInterval: TimeInterval = 300

    /// Every part keeps its last value when a reload fails; its error only marks it as outdated.
    @ObservableState
    struct State: Equatable, Sendable {
        var energy: EnergyDashboard?
        var energyError: String?
        /// When the energy part was last loaded.
        var energyLoadedAt: Date?
        /// Set while a read of the energy part runs, so the timer does not start a second one.
        var energyRequestedAt: Date?
        var status: ServerStatus?
        var statusError: String?
        /// The open windows themselves live in the settings, which feed the badge and the Live Activity.
        var windowsError: String?
    }

    enum Action: Sendable {
        case delegate(Delegate)
        case energyResponse(Result<EnergyDashboard, Error>)
        case pulledToRefresh
        /// Loads the parts no other tab loads.
        case refresh
        case statusResponse(Result<ServerStatus, Error>)
        case task
        case timerTicked
        case windowsResponse(Result<WindowContentState, Error>)

        @CasePathable
        enum Delegate: Equatable, Sendable {
            /// The parts the other tabs hold: the runs and the fireplaces, with `includingHeating` the heating rooms as well.
            case reload(includingHeating: Bool)
        }
    }

    private enum CancelID {
        case energy
        case status
        case windows
    }

    @Dependency(\.continuousClock) var clock
    @Dependency(\.date.now) var now
    @Dependency(\.serverClient) var serverClient

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .delegate:
                return .none

            case let .energyResponse(.success(energy)):
                state.energy = energy
                state.energyError = nil
                state.energyLoadedAt = now
                state.energyRequestedAt = nil
                return .none

            case let .energyResponse(.failure(error)):
                state.energyError = error.localizedDescription
                state.energyRequestedAt = nil
                return .none

            case .pulledToRefresh:
                return .merge(
                    loadStatus(),
                    loadWindows(),
                    loadEnergy(&state),
                    .send(.delegate(.reload(includingHeating: true)))
                )

            case .refresh:
                return .merge(
                    loadStatus(),
                    isHistoryDue(state) ? loadEnergy(&state) : .none
                )

            case let .statusResponse(.success(status)):
                state.status = status
                state.statusError = nil
                return .none

            case let .statusResponse(.failure(error)):
                state.statusError = error.localizedDescription
                return .none

            case .task:
                // Leaving the tab cancels a running read without an answer: nothing is in flight here.
                state.energyRequestedAt = nil
                // Ends with the view's task, so polling stops when the tab is left.
                return .run { send in
                    await send(.timerTicked)
                    for await _ in clock.timer(interval: .seconds(30)) {
                        await send(.timerTicked)
                    }
                }

            case .timerTicked:
                let includesHistory = isHistoryDue(state)
                return .merge(
                    loadStatus(),
                    loadWindows(),
                    includesHistory ? loadEnergy(&state) : .none,
                    .send(.delegate(.reload(includingHeating: includesHistory)))
                )

            case .windowsResponse(.success):
                state.windowsError = nil
                return .none

            case let .windowsResponse(.failure(error)):
                state.windowsError = error.localizedDescription
                return .none
            }
        }
    }

    /// A failed read is due again at once; one without an answer after a minute counts as lost.
    private func isHistoryDue(_ state: State) -> Bool {
        if let loadedAt = state.energyLoadedAt, now.timeIntervalSince(loadedAt) < Self.historyInterval { return false }
        guard let requestedAt = state.energyRequestedAt else { return true }
        return now.timeIntervalSince(requestedAt) >= 60
    }

    private func loadEnergy(_ state: inout State) -> Effect<Action> {
        state.energyRequestedAt = now
        return .run { send in
            await send(.energyResponse(Result { try await serverClient.getEnergyDashboard() }))
        }
        .cancellable(id: CancelID.energy, cancelInFlight: true)
    }

    private func loadStatus() -> Effect<Action> {
        .run { send in
            await send(.statusResponse(Result { try await serverClient.getStatus() }))
        }
        .cancellable(id: CancelID.status, cancelInFlight: true)
    }

    private func loadWindows() -> Effect<Action> {
        .run { send in
            await send(.windowsResponse(Result { try await serverClient.getWindowContentState() }))
        }
        .cancellable(id: CancelID.windows, cancelInFlight: true)
    }
}

// MARK: - View

/// Reads the whole app state: most tiles show what the other tabs already loaded, so a switch or a closed window
/// shows in both places at once.
struct DashboardView: View {
    let store: StoreOf<AppFeature>
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Zero until the page measured itself: one column.
    @State private var width: CGFloat = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                HStack(alignment: .top, spacing: 16) {
                    ForEach(columns, id: \.first) { column in
                        VStack(spacing: 16) {
                            ForEach(column, id: \.self) { kind in
                                tile(kind)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(16)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .background(HeatingPalette.screen)
            .navigationTitle(String(localized: "Dashboard", bundle: .module))
            .refreshable { await store.send(.dashboard(.pulledToRefresh)).finish() }
        }
        .task { await store.send(.dashboard(.task)).finish() }
    }

    private var columns: [[DashboardTileKind]] {
        DashboardLayout.columns(DashboardLayout.tiles(energy: energy, hasFireplace: !store.heating.fireplaces.isEmpty),
                                count: DashboardLayout.columnCount(width: width, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize))
    }

    private var energy: EnergyDashboard? { store.dashboard.energy }
    private var isEnergyOutdated: Bool { store.dashboard.energyError != nil }

    @ViewBuilder
    private func tile(_ kind: DashboardTileKind) -> some View {
        switch kind {
        case .windows:
            WindowsTile(content: store.settings.windowContentState, isOutdated: store.dashboard.windowsError != nil, link: link(to: .overview))
        case .electricityToday:
            ElectricityTodayTile(energy: energy, isOutdated: isEnergyOutdated)
        case .outdoorTemperature:
            OutdoorTemperatureTile(energy: energy, isOutdated: isEnergyOutdated)
        case .electricityDays:
            ElectricityDaysTile(energy: energy, isOutdated: isEnergyOutdated)
        case .electricityMonths:
            MonthsTile(title: String(localized: "Electricity per month", bundle: .module),
                       unit: "kWh",
                       color: .orange,
                       buckets: energy?.electricityMonths,
                       timeZone: energy?.timeZone,
                       isOutdated: isEnergyOutdated)
        case .gasMonths:
            MonthsTile(title: String(localized: "Gas per month", bundle: .module),
                       unit: "m³",
                       color: .blue,
                       buckets: energy?.gasMonths,
                       timeZone: energy?.timeZone,
                       isOutdated: isEnergyOutdated)
        case .heating:
            HeatingRoomsTile(rooms: store.heating.rooms,
                             hasLoaded: store.heating.updatedAt != nil,
                             isOutdated: store.heating.error != nil,
                             link: link(to: .heating))
        case .heatPump:
            HeatPumpTile(measurements: energy?.heatPump, isOutdated: isEnergyOutdated)
        case .fireplace:
            FireplaceTile(fireplaces: store.heating.fireplaces, link: link(to: .heating)) { room, isOn in
                store.send(.heating(.setFireplace(room, isOn)))
            }
        case .car:
            if let car = energy?.car, let timeZone = energy?.timeZone {
                CarTile(car: car, timeZone: timeZone, isOutdated: isEnergyOutdated)
            }
        case .solar:
            if let solarToday = energy?.solarToday {
                SolarTile(solarToday: solarToday, isOutdated: isEnergyOutdated)
            }
        case .runs:
            RunsTile(runs: store.overview.recentRuns,
                     hasLoaded: store.overview.lastUpdated != nil,
                     isOutdated: store.overview.error != nil,
                     link: link(to: .overview))
        case .condition:
            ConditionTile(lines: conditionLines, error: error, link: link(to: .settings))
        }
    }

    private var conditionLines: [DashboardCondition] {
        DashboardCondition.lines(status: store.dashboard.status,
                                 isUnreachable: store.dashboard.statusError != nil,
                                 incompleteConfig: store.overview.incompleteConfig,
                                 devices: store.heating.devices,
                                 batteryThreshold: store.settings.batteryThreshold)
    }

    /// The first reason why a part is outdated; shown once instead of in every tile.
    private var error: String? {
        store.dashboard.statusError ?? store.dashboard.energyError ?? store.dashboard.windowsError ?? store.overview.error ?? store.heating.error
    }

    private func link(to tab: AppFeature.Tab) -> DashboardLink {
        DashboardLink(tab: tab) { store.selectedTab = tab }
    }
}

// MARK: - Previews

#Preview("iPhone") {
    DashboardView(store: Store(initialState: DashboardPreviewData.state) { AppFeature() })
        .frame(width: 402, height: 900)
}

#Preview("iPad dark") {
    DashboardView(store: Store(initialState: DashboardPreviewData.state) { AppFeature() })
        .frame(width: 1_180, height: 820)
        .environment(\.colorScheme, .dark)
}

#Preview("Loading") {
    DashboardView(store: Store(initialState: AppFeature.State()) { AppFeature() })
        .frame(width: 402, height: 900)
}
