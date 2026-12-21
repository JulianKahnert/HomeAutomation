//
//  AppFeature.swift
//  ControllerFeatures
//
//  Root app feature coordinating all tabs
//

import ComposableArchitecture
import Foundation
import HAModels
import Logging
import SwiftUI

@Reducer
struct AppFeature: Sendable {

    private static let logger = Logger(label: "AppFeature")

    private enum CancelID {
        case liveActivityMonitoring
    }

    // MARK: - State

    @ObservableState
    struct State: Equatable, Sendable {
        var selectedTab: Tab = .dashboard
        var dashboard = DashboardFeature.State()
        var overview = OverviewFeature.State()
        var automations = AutomationsFeature.State()
        var heating = HeatingFeature.State()
        var settings = SettingsFeature.State()

        var openWindowsCount: Int? {
            settings.windowContentState?.openCount
        }
    }

    // MARK: - Tab

    enum Tab: Sendable, Equatable, CaseIterable {
        case dashboard
        case overview
        case automations
        case heating
        case settings

        var title: String {
            switch self {
            case .dashboard: return String(localized: "Dashboard", bundle: .module)
            case .overview: return String(localized: "Overview", bundle: .module)
            case .automations: return String(localized: "Automations", bundle: .module)
            case .heating: return String(localized: "Heating", bundle: .module)
            case .settings: return String(localized: "Settings", bundle: .module)
            }
        }

        var systemImage: String {
            switch self {
            case .dashboard: return "square.grid.2x2"
            case .overview: return "house"
            case .automations: return "lamp.floor"
            case .heating: return "thermometer.high"
            case .settings: return "gear"
            }
        }
    }

    // MARK: - Action

    enum Action: Sendable, BindableAction {
        case dashboard(DashboardFeature.Action)
        case overview(OverviewFeature.Action)
        case automations(AutomationsFeature.Action)
        case heating(HeatingFeature.Action)
        case settings(SettingsFeature.Action)

        // Live Activities & Push Notifications
        case startMonitoringLiveActivities
        case registerPushToken(PushToken)
        case unregisterLiveActivityToken(String)
        case clearDeliveredNotifications
        /// A silent push of the server asks to remove the delivered notifications of this id.
        case retractNotification(id: String)
        case registerForPushesIfAuthorized
        /// Reports the update tokens of the running Live Activities, so the server drops those of activities that ended unseen.
        case syncLiveActivityTokens

        // Scene phase changes
        case scenePhaseChanged(old: ScenePhase, new: ScenePhase)
        case refreshAll

        case binding(BindingAction<State>)
    }

    // MARK: - Dependencies

    @Dependency(\.liveActivity) var liveActivity
    @Dependency(\.pushNotification) var pushNotification
    @Dependency(\.serverClient) var serverClient

    // MARK: - Body

    var body: some ReducerOf<Self> {
        BindingReducer()

        Scope(\.dashboard, action: \.dashboard) {
            DashboardFeature()
        }

        Scope(\.overview, action: \.overview) {
            OverviewFeature()
        }

        Scope(\.automations, action: \.automations) {
            AutomationsFeature()
        }

        Scope(\.heating, action: \.heating) {
            HeatingFeature()
        }

        Scope(\.settings, action: \.settings) {
            SettingsFeature()
        }

        Reduce { state, action in
            switch action {
            case let .dashboard(.delegate(.reload(includingHeating))):
                return .merge(
                    .send(.overview(.refresh)),
                    .send(.heating(includingHeating ? .refresh : .reloadFireplaces))
                )

            case let .dashboard(.windowsResponse(.success(contentState))):
                // Only a change: handing on every poll would start a Live Activity the user dismissed again and again.
                guard contentState != state.settings.windowContentState else { return .none }
                return .send(.settings(.windowStatesResponse(.success(contentState))))

            case .dashboard:
                return .none

            case let .overview(.delegate(.openAutomation(name))):
                state.selectedTab = .automations
                return .send(.automations(.openAutomation(name)))

            case .overview:
                return .none

            case .automations:
                return .none

            case .heating:
                return .none

            case .settings:
                return .none

            // MARK: - Live Activities

            case .startMonitoringLiveActivities:
                guard state.settings.liveActivitiesEnabled else {
                    Self.logger.debug("Skipping live activity monitoring (disabled)")
                    // The server may still hold a push-to-start token of this device: a window activity it starts
                    // would get no update token, so nobody could update or end it. The start wakes the app, which
                    // ends it here; a monitoring that ran before the switch-off stops as well.
                    return .merge(
                        .cancel(id: CancelID.liveActivityMonitoring),
                        .run { _ in await liveActivity.stopActivity() }
                    )
                }

                Self.logger.info("Starting live activity token monitoring")
                return .run { send in
                    await withTaskGroup(of: Void.self) { group in
                        group.addTask {
                            await liveActivity.pushToStartTokenUpdates { token in
                                await send(.registerPushToken(token))
                            }
                        }

                        group.addTask {
                            await liveActivity.pushTokenUpdates({ token in
                                await send(.registerPushToken(token))
                            }, { tokenString in
                                await send(.unregisterLiveActivityToken(tokenString))
                            })
                        }
                    }
                }
                .cancellable(id: CancelID.liveActivityMonitoring, cancelInFlight: true)

            // MARK: - Push Notifications

            case let .registerPushToken(token):
                Self.logger.info("Registering push token: type=\(token.type)")
                return .run { _ in
                    do {
                        try await serverClient.registerDevice(token)
                        Self.logger.info("Successfully registered push token: type=\(token.type)")
                    } catch {
                        Self.logger.error("Failed to register push token: type=\(token.type), error=\(error)")
                    }
                }

            case let .unregisterLiveActivityToken(tokenString):
                return .run { _ in
                    do {
                        try await serverClient.deleteLiveActivityToken(tokenString)
                        Self.logger.info("Unregistered the update token of an ended Live Activity")
                    } catch {
                        Self.logger.error("Failed to unregister the update token of an ended Live Activity: \(error)")
                    }
                }

            case .registerForPushesIfAuthorized:
                // Never asks for the permission (Settings does); a renewed or dropped token reaches the server.
                return .run { _ in
                    guard await pushNotification.isAuthorized() else { return }
                    await pushNotification.registerForRemoteNotifications()
                }

            case .syncLiveActivityTokens:
                guard state.settings.liveActivitiesEnabled else { return .none }
                return .run { _ in
                    let running = await liveActivity.runningUpdateTokens()
                    for (activityType, tokens) in running.tokensByType {
                        do {
                            try await serverClient.syncLiveActivityTokens(running.deviceName, activityType, tokens)
                        } catch {
                            Self.logger.error("Failed to sync the Live Activity tokens: type=\(activityType), error=\(error)")
                        }
                    }
                }

            case let .retractNotification(id):
                return .run { _ in
                    await pushNotification.removeDeliveredNotifications(id)
                }

            case .clearDeliveredNotifications:
                return .run { _ in
                    await pushNotification.clearDeliveredNotifications()
                }

            // MARK: - Scene Phase Changes

            case let .scenePhaseChanged(old: oldPhase, new: newPhase):
                Self.logger.info("Scene phase: \(oldPhase) -> \(newPhase)")

                guard newPhase == .active else {
                    return .none
                }

                // Only refresh when transitioning FROM inactive or background TO active
                guard oldPhase == .inactive || oldPhase == .background else {
                    return .none
                }

                return .send(.refreshAll)

            case .refreshAll:
                return .merge(
                    .send(.dashboard(.refresh)),
                    .send(.overview(.refresh)),
                    .send(.automations(.refresh)),
                    .send(.heating(.refresh)),
                    .send(.settings(.refreshWindowStates)),
                    .send(.startMonitoringLiveActivities),
                    .send(.clearDeliveredNotifications),
                    .send(.registerForPushesIfAuthorized),
                    .send(.syncLiveActivityTokens)
                )

            case .binding:
                return .none
            }
        }
    }
}

struct AppView: View {
    @Bindable var store: StoreOf<AppFeature>

    var body: some View {
        TabView(selection: $store.selectedTab) {
            Tab(
                AppFeature.Tab.dashboard.title,
                systemImage: AppFeature.Tab.dashboard.systemImage,
                value: AppFeature.Tab.dashboard
            ) {
                DashboardView(store: store)
            }

            Tab(
                AppFeature.Tab.overview.title,
                systemImage: AppFeature.Tab.overview.systemImage,
                value: AppFeature.Tab.overview
            ) {
                OverviewView(
                    store: store.scope(\.overview, action: \.overview),
                    openWindows: store.settings.windowContentState?.windows ?? []
                )
            }
            .badge(store.openWindowsCount ?? 0)

            Tab(
                AppFeature.Tab.automations.title,
                systemImage: AppFeature.Tab.automations.systemImage,
                value: AppFeature.Tab.automations
            ) {
                AutomationsView(
                    store: store.scope(\.automations, action: \.automations)
                )
            }

            Tab(
                AppFeature.Tab.heating.title,
                systemImage: AppFeature.Tab.heating.systemImage,
                value: AppFeature.Tab.heating
            ) {
                HeatingView(store: store.scope(\.heating, action: \.heating))
            }

            Tab(
                AppFeature.Tab.settings.title,
                systemImage: AppFeature.Tab.settings.systemImage,
                value: AppFeature.Tab.settings
            ) {
                SettingsView(
                    store: store.scope(\.settings, action: \.settings)
                )
            }
        }
        // Above the tabs: the fireplace is switched in two of them, and one alert must answer for both.
        .alert(String(localized: "Fireplace not switched", bundle: .module), isPresented: Binding(get: { store.heating.fireplaceError != nil },
                                                                                                  set: { if !$0 { store.send(.heating(.dismissFireplaceError)) } })) {
            Button(String(localized: "OK", bundle: .module)) {}
        } message: {
            Text(store.heating.fireplaceError ?? "")
        }
        .onSceneChange { oldPhase, newPhase in
            store.send(.scenePhaseChanged(old: oldPhase, new: newPhase))
        }
    }
}

#Preview {
    AppView(
        store: Store(initialState: AppFeature.State()) {
            AppFeature()
        }
    )
}
