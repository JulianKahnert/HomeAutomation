//
//  DashboardFeatureTests.swift
//  ControllerTests
//
//  The Dashboard tab: what it loads and when, that a failed part keeps its values, and how it shares the windows and
//  the fireplaces with the other tabs
//

import ComposableArchitecture
@testable import Controller
import Foundation
import HAModels
import ServerClient
import Testing

@MainActor
@Suite("DashboardFeature")
struct DashboardFeatureTests {
    private struct Unreachable: Error, LocalizedError { var errorDescription: String? { "unreachable" } }

    private let start = Date(timeIntervalSince1970: 1_000_000)
    private let energy = EnergyDashboard(outdoorTemperature: 4.5, electricityToday: 11.8)
    private let status = ServerStatus(adapter: .init(state: "connected"), jobs: [])
    private let living = HeatingPreviewData.livingRoomID

    private func fireplace(_ state: FireplaceState) -> FireplaceInfo {
        FireplaceInfo(roomID: living, roomName: "Wohnzimmer", homeName: "Zuhause", state: state)
    }

    // MARK: Loading

    @Test("pulling to refresh loads every part and asks for those of the other tabs, the heating included")
    func pullLoadsEverything() async {
        let energy = energy, status = status
        let store = TestStore(initialState: DashboardFeature.State()) {
            DashboardFeature()
        } withDependencies: {
            $0.date.now = start
            $0.serverClient.getEnergyDashboard = { energy }
            $0.serverClient.getStatus = { status }
            $0.serverClient.getWindowContentState = { .empty }
        }
        // The parts load side by side, so the order of their answers is open.
        store.exhaustivity = .off

        await store.send(.pulledToRefresh)
        await store.receive(\.delegate.reload, true)
        await store.finish()
        await store.skipReceivedActions()

        #expect(store.state.energy == energy)
        #expect(store.state.energyLoadedAt == start)
        #expect(store.state.energyRequestedAt == nil)
        #expect(store.state.status == status)
    }

    @Test("a part that fails keeps its old value and its error, while the others go on")
    func partialFailureKeepsValues() async {
        let status = status
        let store = TestStore(initialState: DashboardFeature.State(energy: energy, energyLoadedAt: start)) {
            DashboardFeature()
        } withDependencies: {
            $0.date.now = start
            $0.serverClient.getEnergyDashboard = { throw Unreachable() }
            $0.serverClient.getStatus = { status }
            $0.serverClient.getWindowContentState = { throw Unreachable() }
        }
        store.exhaustivity = .off

        await store.send(.pulledToRefresh)
        await store.finish()
        await store.skipReceivedActions()

        #expect(store.state.energy == energy)
        #expect(store.state.energyError == "unreachable")
        #expect(store.state.windowsError == "unreachable")
        #expect(store.state.status == status)
        #expect(store.state.statusError == nil)
    }

    @Test("the next success clears the error")
    func successClearsError() async {
        let store = TestStore(initialState: DashboardFeature.State(energyError: "old", statusError: "old", windowsError: "old")) {
            DashboardFeature()
        } withDependencies: {
            $0.date.now = start
        }

        await store.send(.energyResponse(.success(energy))) {
            $0.energy = self.energy
            $0.energyError = nil
            $0.energyLoadedAt = self.start
        }
        await store.send(.statusResponse(.success(status))) {
            $0.status = self.status
            $0.statusError = nil
        }
        await store.send(.windowsResponse(.success(.empty))) { $0.windowsError = nil }
    }

    // MARK: Timer

    @Test("the timer reads the status every 30 seconds and the history every five minutes, until the tab is left")
    func timer() async {
        let clock = TestClock()
        let now = LockIsolated(start)
        let energyReads = LockIsolated(0)
        let statusReads = LockIsolated(0)
        let energy = energy, status = status
        let store = TestStore(initialState: DashboardFeature.State()) {
            DashboardFeature()
        } withDependencies: {
            $0.continuousClock = clock
            $0.date = DateGenerator { now.value }
            $0.serverClient.getEnergyDashboard = { energyReads.withValue { $0 += 1 }; return energy }
            $0.serverClient.getStatus = { statusReads.withValue { $0 += 1 }; return status }
            $0.serverClient.getWindowContentState = { .empty }
        }
        store.exhaustivity = .off

        let task = await store.send(.task)
        await store.receive(\.delegate.reload, true)
        await store.receive(\.energyResponse.success)
        await store.receive(\.statusResponse.success)
        #expect(energyReads.value == 1)

        now.withValue { $0 += 30 }
        await clock.advance(by: .seconds(30))
        await store.receive(\.delegate.reload, false)
        await store.receive(\.statusResponse.success)
        #expect(energyReads.value == 1)
        #expect(statusReads.value == 2)

        now.withValue { $0 += 270 }
        await clock.advance(by: .seconds(30))
        await store.receive(\.delegate.reload, true)
        await store.receive(\.energyResponse.success)
        await store.receive(\.statusResponse.success)
        #expect(energyReads.value == 2)

        await task.cancel()
        await clock.advance(by: .seconds(600))
        #expect(energyReads.value == 2)
        #expect(statusReads.value == 3)
    }

    @Test("a second read does not start while one runs, but does when its answer is a minute late", arguments: [(59.0, 0), (60.0, 1)])
    func runningReadIsNotRepeated(age: TimeInterval, reads: Int) async {
        let energyReads = LockIsolated(0)
        let energy = energy, status = status
        let store = TestStore(initialState: DashboardFeature.State(energyRequestedAt: start)) {
            DashboardFeature()
        } withDependencies: {
            $0.date.now = start.addingTimeInterval(age)
            $0.serverClient.getEnergyDashboard = { energyReads.withValue { $0 += 1 }; return energy }
            $0.serverClient.getStatus = { status }
        }
        store.exhaustivity = .off

        await store.send(.refresh)
        await store.finish()

        #expect(energyReads.value == reads)
    }

    // MARK: Shared with the other tabs

    @Test("the open windows of the dashboard reach the badge")
    func windowsReachTheBadge() async {
        let window = WindowContentState.Window(id: WindowContentState.Window.id(room: "Küche", name: "Fenster"),
                                               name: "Fenster",
                                               room: "Küche",
                                               opened: start,
                                               closeBy: start.addingTimeInterval(1_500),
                                               isOverdue: false)
        var state = AppFeature.State()
        state.settings.$liveActivitiesEnabled.withLock { $0 = false }
        let store = TestStore(initialState: state) { AppFeature() }
        store.exhaustivity = .off

        await store.send(.dashboard(.windowsResponse(.success(WindowContentState(sortedWindows: [window])))))
        await store.receive(\.settings.windowStatesResponse.success)

        #expect(store.state.openWindowsCount == 1)
    }

    @Test("unchanged windows are not handed on, so a dismissed Live Activity stays away")
    func unchangedWindowsStayInTheDashboard() async {
        var state = AppFeature.State()
        state.settings.windowContentState = .empty
        let store = TestStore(initialState: state) { AppFeature() }

        await store.send(.dashboard(.windowsResponse(.success(.empty))))
    }

    @Test("a failed read of the windows keeps those shown")
    func failedWindowsKeepTheOld() async {
        var state = AppFeature.State()
        state.settings.windowContentState = .empty
        let store = TestStore(initialState: state) { AppFeature() }

        await store.send(.dashboard(.windowsResponse(.failure(Unreachable())))) {
            $0.dashboard.windowsError = "unreachable"
        }
    }

    /// The app with one fireplace that is off; the switch and the next read answer as given.
    private func fireplaceStore(switching: @escaping @Sendable (RoomID, Bool) async throws -> FireplaceState,
                                loaded: [FireplaceInfo]) -> TestStoreOf<AppFeature> {
        var state = AppFeature.State()
        state.heating.fireplaces = [fireplace(.off)]
        let start = start
        return TestStore(initialState: state) {
            AppFeature()
        } withDependencies: {
            $0.date = .constant(start)
            $0.serverClient.setFireplace = switching
            $0.serverClient.getFireplaces = { loaded }
        }
    }

    @Test("switching the fireplace shows it at once and keeps the server's answer")
    func fireplaceOn() async {
        let answer = FireplaceState(isOn: true, since: start.addingTimeInterval(2))
        let store = fireplaceStore(switching: { _, _ in answer }, loaded: [])

        await store.send(.heating(.setFireplace(living, true))) {
            $0.heating.fireplaces = [self.fireplace(FireplaceState(isOn: true, since: self.start))]
        }
        await store.receive(\.heating.fireplaceSwitched) { $0.heating.fireplaces = [self.fireplace(answer)] }
    }

    @Test("a failed switch goes back to what the server says and sets the error of the shared alert")
    func fireplaceFails() async {
        let store = fireplaceStore(switching: { _, _ in throw Unreachable() }, loaded: [fireplace(.off)])

        await store.send(.heating(.setFireplace(living, true))) {
            $0.heating.fireplaces = [self.fireplace(FireplaceState(isOn: true, since: self.start))]
        }
        await store.receive(\.heating.fireplaceSwitched) { $0.heating.fireplaceError = "unreachable" }
        await store.receive(\.heating.fireplacesLoaded.success) { $0.heating.fireplaces = [self.fireplace(.off)] }
    }

    @Test("a busy server keeps the shown state without an error and is asked again")
    func fireplaceBusy() async {
        let clock = TestClock()
        let applied = fireplace(FireplaceState(isOn: true, since: start.addingTimeInterval(3)))
        let store = fireplaceStore(switching: { _, _ in throw ServerClientError.busy }, loaded: [applied])
        store.dependencies.continuousClock = clock

        await store.send(.heating(.setFireplace(living, true))) {
            $0.heating.fireplaces = [self.fireplace(FireplaceState(isOn: true, since: self.start))]
        }
        await store.receive(\.heating.fireplaceSwitched)
        #expect(store.state.heating.fireplaceError == nil)
        await clock.advance(by: .seconds(5))
        await store.receive(\.heating.fireplacesLoaded.success) { $0.heating.fireplaces = [applied] }
    }

    @Test("between two history reads the timer reloads the fireplaces and the runs, not the heating rooms")
    func reloadWithoutHeating() async {
        let burning = fireplace(FireplaceState(isOn: true, since: start))
        let store = fireplaceStore(switching: { _, _ in .off }, loaded: [burning])
        store.dependencies.serverClient.isHealthy = { true }
        store.dependencies.serverClient.configState = { .complete }
        store.dependencies.serverClient.getAutomations = { [] }
        store.dependencies.serverClient.getRecentRuns = { _, _ in [] }
        store.exhaustivity = .off

        // `getHeatingOverview` stays unimplemented: a call would report an issue.
        await store.send(.dashboard(.delegate(.reload(includingHeating: false))))
        await store.finish()
        await store.skipReceivedActions()

        #expect(store.state.heating.fireplaces == [burning])
        #expect(store.state.overview.isHealthy == true)
    }
}
