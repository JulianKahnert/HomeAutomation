//
//  AppFeatureTests.swift
//  ControllerFeaturesTests
//
//  Tests for AppFeature scene phase change handling
//

import ComposableArchitecture
@testable import Controller
import Dependencies
import HAModels
import SwiftUI
import Testing

@Suite("AppFeature Tests")
struct AppFeatureTests {

    @Test("activation from inactive or background sends refreshAll", arguments: [ScenePhase.inactive, .background])
    @MainActor
    func activationRefreshesAll(oldPhase: ScenePhase) async {
        let opened = Date(timeIntervalSince1970: 0)
        let window = WindowContentState.Window(
            id: WindowContentState.Window.id(room: "Kitchen", name: "Window"),
            name: "Window",
            room: "Kitchen",
            opened: opened,
            closeBy: opened.addingTimeInterval(3600),
            isOverdue: false
        )
        let windows = WindowContentState(windows: [window], openCount: 1, overdueCount: 0)
        let store = TestStore(initialState: AppFeature.State()) {
            AppFeature()
        } withDependencies: {
            $0.date.now = opened
            $0.serverClient.isHealthy = { true }
            $0.serverClient.configState = { .complete }
            $0.serverClient.getAutomations = { [AutomationInfo(name: "Night Light", isActive: true, isRunning: false)] }
            $0.serverClient.getRecentRuns = { _, _ in [] }
            $0.serverClient.getHeatingOverview = { HeatingOverview(rooms: []) }
            $0.serverClient.getEnergyDashboard = { EnergyDashboard(electricityToday: 11.8) }
            $0.serverClient.getStatus = { StatusPreviewData.status }
            $0.serverClient.getFireplaces = { [] }
            $0.serverClient.getDevices = { [] }
            $0.serverClient.getWindowContentState = { windows }
            $0.liveActivity.hasActiveActivities = { false }
            $0.liveActivity.startActivity = { _ in }
            $0.liveActivity.pushToStartTokenUpdates = { _ in }
            $0.liveActivity.pushTokenUpdates = { _, _ in }
            $0.liveActivity.runningUpdateTokens = { RunningUpdateTokens(deviceName: "phone", tokensByType: [:]) }
            $0.pushNotification.clearDeliveredNotifications = { }
            $0.pushNotification.isAuthorized = { true }
            $0.pushNotification.registerForRemoteNotifications = { }
        }
        // Five children refresh at once, so the order of their answers is not fixed; each child tests its own
        // refresh. This test pins that activation reaches all of them.
        store.exhaustivity = .off

        await store.send(.scenePhaseChanged(old: oldPhase, new: .active))
        await store.receive(\.refreshAll)
        await store.finish()
        await store.skipReceivedActions()

        #expect(store.state.automations.automations.map(\.name) == ["Night Light"])
        #expect(store.state.settings.windowContentState?.windows.first?.room == "Kitchen")
        #expect(store.state.dashboard.energy?.electricityToday == 11.8)
        #expect(store.state.dashboard.status == StatusPreviewData.status)
    }

    @Test("the app opens on the dashboard, the first tab")
    @MainActor
    func opensOnTheDashboard() {
        #expect(AppFeature.State().selectedTab == .dashboard)
        #expect(AppFeature.Tab.allCases.first == .dashboard)
    }

    @Test("scenePhaseChanged ignores non-active transitions")
    @MainActor
    func testScenePhaseChangedIgnoresNonActiveTransitions() async {
        let store = TestStore(initialState: AppFeature.State()) {
            AppFeature()
        }

        // Send the scene change action for active -> background transition
        // This should not trigger any refresh actions
        await store.send(.scenePhaseChanged(old: .active, new: .background))

        // No refresh actions should be dispatched
    }

    @Test("scenePhaseChanged ignores active to inactive transition")
    @MainActor
    func testScenePhaseChangedIgnoresActiveToInactive() async {
        let store = TestStore(initialState: AppFeature.State()) {
            AppFeature()
        }

        // Send the scene change action for active -> inactive transition
        // This should not trigger any refresh actions
        await store.send(.scenePhaseChanged(old: .active, new: .inactive))

        // No refresh actions should be dispatched
    }

    @Test("retractNotification removes the delivered notifications of the id")
    @MainActor
    func retractsDeliveredNotifications() async {
        let removed = LockIsolated<[String]>([])
        let store = TestStore(initialState: AppFeature.State()) {
            AppFeature()
        } withDependencies: {
            $0.pushNotification.removeDeliveredNotifications = { id in removed.withValue { $0.append(id) } }
        }

        await store.send(.retractNotification(id: "send-notification|kamin"))
        await store.finish()

        #expect(removed.value == ["send-notification|kamin"])
    }

    @Test("registerForPushesIfAuthorized registers when the permission is granted")
    @MainActor
    func registersWhenAuthorized() async {
        let registered = LockIsolated(0)
        let store = TestStore(initialState: AppFeature.State()) {
            AppFeature()
        } withDependencies: {
            $0.pushNotification.isAuthorized = { true }
            $0.pushNotification.registerForRemoteNotifications = { registered.withValue { $0 += 1 } }
        }

        await store.send(.registerForPushesIfAuthorized)
        await store.finish()

        #expect(registered.value == 1)
    }

    @Test("registerForPushesIfAuthorized neither registers nor asks without permission")
    @MainActor
    func doesNotRegisterWithoutPermission() async {
        let registered = LockIsolated(0)
        let store = TestStore(initialState: AppFeature.State()) {
            AppFeature()
        } withDependencies: {
            $0.pushNotification.isAuthorized = { false }
            $0.pushNotification.registerForRemoteNotifications = { registered.withValue { $0 += 1 } }
            // requestAuthorization stays unimplemented: a call would report an issue
        }

        await store.send(.registerForPushesIfAuthorized)
        await store.finish()

        #expect(registered.value == 0)
    }

    @Test("returning to the foreground registers for pushes when permitted")
    @MainActor
    func foregroundRegisters() async {
        let registered = LockIsolated(0)
        let store = TestStore(initialState: AppFeature.State()) {
            AppFeature()
        } withDependencies: {
            $0.pushNotification.isAuthorized = { true }
            $0.pushNotification.registerForRemoteNotifications = { registered.withValue { $0 += 1 } }
            $0.date.now = Date(timeIntervalSince1970: 0)
            $0.liveActivity.stopActivity = { }
            $0.pushNotification.clearDeliveredNotifications = { }
            $0.serverClient.isHealthy = { true }
            $0.serverClient.configState = { .complete }
            $0.serverClient.getAutomations = { [] }
            $0.serverClient.getRecentRuns = { _, _ in [] }
            $0.serverClient.getHeatingOverview = { HeatingOverview(rooms: []) }
            $0.serverClient.getEnergyDashboard = { EnergyDashboard(electricityToday: 11.8) }
            $0.serverClient.getStatus = { StatusPreviewData.status }
            $0.serverClient.getFireplaces = { [] }
            $0.serverClient.getDevices = { [] }
            $0.serverClient.getWindowContentState = { WindowContentState(windows: [], openCount: 0, overdueCount: 0) }
            $0.liveActivity.hasActiveActivities = { false }
            $0.liveActivity.startActivity = { _ in }
            $0.liveActivity.pushToStartTokenUpdates = { _ in }
            $0.liveActivity.pushTokenUpdates = { _, _ in }
            $0.liveActivity.runningUpdateTokens = { RunningUpdateTokens(deviceName: "phone", tokensByType: [:]) }
        }
        store.exhaustivity = .off

        await store.send(.scenePhaseChanged(old: .background, new: .active))
        await store.finish()

        #expect(registered.value == 1)
    }

    @Test("returning to the foreground syncs the update tokens of the running activities per type")
    @MainActor
    func foregroundSyncsTokens() async {
        let synced = LockIsolated<[String]>([])
        let store = TestStore(initialState: AppFeature.State()) {
            AppFeature()
        } withDependencies: {
            $0.liveActivity.runningUpdateTokens = { RunningUpdateTokens(deviceName: "phone", tokensByType: ["WindowAttributes": ["abc"], "FireplaceAttributes": []]) }
            $0.serverClient.syncLiveActivityTokens = { device, type, tokens in
                synced.withValue { $0.append("\(device)/\(type):\(tokens.joined(separator: ","))") }
            }
        }

        await store.send(.syncLiveActivityTokens)
        await store.finish()

        #expect(Set(synced.value) == ["phone/WindowAttributes:abc", "phone/FireplaceAttributes:"])
    }

    @Test("the monitoring ends the window activities instead of observing them when Live Activities are disabled")
    @MainActor
    func monitoringEndsActivitiesWhenDisabled() async {
        let stopped = LockIsolated(0)
        var state = AppFeature.State()
        state.settings.$liveActivitiesEnabled.withLock { $0 = false }
        let store = TestStore(initialState: state) {
            AppFeature()
        } withDependencies: {
            $0.liveActivity.stopActivity = { stopped.withValue { $0 += 1 } }
        }
        // Any call of `pushTokenUpdates` or `pushToStartTokenUpdates` would report an unimplemented dependency.
        await store.send(.startMonitoringLiveActivities)
        await store.finish()

        #expect(stopped.value == 1)
    }

    @Test("the token sync is skipped when Live Activities are disabled")
    @MainActor
    func syncSkippedWhenDisabled() async {
        var state = AppFeature.State()
        state.settings.$liveActivitiesEnabled.withLock { $0 = false }
        let store = TestStore(initialState: state) {
            AppFeature()
        }
        // Any call of `runningUpdateTokens` or `syncLiveActivityTokens` would report an unimplemented dependency.
        await store.send(.syncLiveActivityTokens)
        await store.finish()
    }
}
