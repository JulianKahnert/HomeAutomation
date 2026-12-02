//
//  AutomationDetailsTests.swift
//  ControllerTests
//

import ComposableArchitecture
@testable import Controller
import Foundation
import HAModels
import ServerClient
import Testing

@MainActor
@Suite("AutomationDetails")
struct AutomationDetailsTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private let motion = AutomationProperty(functionId: UUID(), deviceId: UUID(), deviceName: "Eve Motion", roomName: "Hall", homeName: "Zuhause", valueKind: "motionSensor")
    private let thermo = AutomationProperty(functionId: UUID(), deviceId: UUID(), deviceName: "Thermo", roomName: "Hall", valueKind: "temperatureSensor")

    private func info(type: String, recordsRuns: Bool = true, isRunning: Bool = false, properties: [AutomationProperty] = []) -> AutomationInfo {
        AutomationInfo(name: "Night Light", isActive: true, isRunning: isRunning, type: type, recordsRuns: recordsRuns, properties: properties)
    }

    @Test("runs of the last 24 hours are loaded when the automation records them")
    func runsLoadedWhenRecorded() async {
        let recorded = AutomationRun(
            automationName: "Night Light",
            startedAt: now,
            trigger: AutomationTrigger(kind: .sunset, key: nil, summary: "Sunset"),
            outcome: .completed
        )
        let store = TestStore(initialState: AutomationDetails.State(automation: Shared(value: info(type: "Turn")))) {
            AutomationDetails()
        } withDependencies: {
            $0.date.now = now
            $0.serverClient.getRuns = { name, start, _, _ in
                name == "Night Light" && start == now.addingTimeInterval(-86_400) ? [recorded] : []
            }
        }

        await store.send(.task) {
            $0.end = now
        }
        await store.receive(\.runsResponse.success) {
            $0.runs = [recorded]
        }
    }

    @Test("an automation without run recording requests no runs")
    func noRunsWhenNotRecorded() async {
        let store = TestStore(initialState: AutomationDetails.State(automation: Shared(value: info(type: "HealthCheck", recordsRuns: false)))) {
            AutomationDetails()
        } withDependencies: {
            $0.date.now = now
            $0.serverClient.getRuns = { _, _, _, _ in
                Issue.record("runs must not be requested")
                return []
            }
        }

        await store.send(.task) {
            $0.end = now
        }
    }

    @Test("the MotionAtNight chart loads the location and the history of the properties it draws")
    func motionAtNightChartLoadsOwnDevices() async {
        let motionHistory = PropertyHistory(property: motion, items: [])
        let location = Location(latitude: 1, longitude: 2)
        let store = TestStore(initialState: AutomationDetails.State(automation: Shared(value: info(type: "MotionAtNight", recordsRuns: false, properties: [motion, thermo])))) {
            AutomationDetails()
        } withDependencies: {
            $0.date.now = now
            $0.serverClient.getHomeLocations = { [HomeLocation(home: "Zuhause", location: location)] }
            $0.serverClient.getFunctionHistory = { functionId, _, _, _, _, _, _ in
                // Only the motion sensor is asked for: a thermometer is no part of the chart.
                #expect(functionId == motion.functionId)
                return EntityHistoryResponse(items: [], nextCursor: nil)
            }
        }

        await store.send(.task) {
            $0.end = now
        }
        await store.receive(\.locationResponse.success) {
            $0.$homeLocations.withLock { $0 = [HomeLocation(home: "Zuhause", location: location)] }
        }
        await store.receive(\.historiesResponse.success) {
            $0.histories = [motionHistory]
        }
    }

    @Test("a successful stop marks the automation as not running and reloads")
    func stopMarksNotRunningAndReloads() async {
        let store = TestStore(initialState: AutomationDetails.State(automation: Shared(value: info(type: "Turn", recordsRuns: false, isRunning: true)))) {
            AutomationDetails()
        } withDependencies: {
            $0.date.now = now
            $0.serverClient.stop = { _ in }
            $0.serverClient.getRuns = { _, _, _, _ in [] }
        }

        await store.send(.stopAutomation) {
            $0.isLoading = true
        }
        // `\.stopOperationResponse.success` on `Result<Void, Error>` crashes the Swift 6.4 beta compiler.
        await store.receive(\.stopOperationResponse) {
            $0.isLoading = false
            $0.end = now
            $0.$automation.withLock { $0.isRunning = false }
        }
    }

    @Test("a failed change and a failed stop name what failed")
    func failureTexts() async {
        struct Failure: Error, LocalizedError { var errorDescription: String? { "boom" } }
        let store = TestStore(initialState: AutomationDetails.State(automation: Shared(value: info(type: "Turn", isRunning: true)))) {
            AutomationDetails()
        } withDependencies: {
            $0.serverClient.activate = { _ in throw Failure() }
            $0.serverClient.stop = { _ in throw Failure() }
        }

        await store.send(.updateIsActive(true)) { $0.isLoading = true }
        await store.receive(\.isActiveOperationResponse) {
            $0.isLoading = false
            $0.error = "Failed to change Night Light: boom"
        }
        await store.send(.stopAutomation) {
            $0.error = nil
            $0.isLoading = true
        }
        await store.receive(\.stopOperationResponse) {
            $0.isLoading = false
            $0.error = "Failed to stop Night Light: boom"
        }
    }

    @Test("a busy server keeps the new value without an error and reloads after a short delay")
    func busyKeepsValueAndReloads() async {
        let clock = TestClock()
        let reloaded = AutomationInfo(name: "Night Light", isActive: false, isRunning: false, type: "Turn", recordsRuns: true)
        let store = TestStore(initialState: AutomationDetails.State(automation: Shared(value: info(type: "Turn")))) {
            AutomationDetails()
        } withDependencies: {
            $0.continuousClock = clock
            $0.serverClient.deactivate = { _ in throw ServerClientError.busy }
            $0.serverClient.getAutomations = { [reloaded] }
        }

        await store.send(.updateIsActive(false)) { $0.isLoading = true }
        await store.receive(\.isActiveOperationResponse) {
            $0.isLoading = false
            $0.$automation.withLock { $0.isActive = false }
        }
        await clock.advance(by: .seconds(5))
        await store.receive(\.automationsResponse.success) {
            $0.$automation.withLock { $0 = reloaded }
        }
    }
}
