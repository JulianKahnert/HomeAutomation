//
//  StatusFeatureTests.swift
//  ControllerTests
//
//  The Status board: loads on appear and on pull-to-refresh (no polling), an unreachable server
//  shows the error card until "Try Again" succeeds, and the four job states map to icon, tint and text.
//

import ComposableArchitecture
@testable import Controller
import Foundation
import HAModels
import SwiftUI
import Testing

@MainActor
@Suite("StatusFeature")
struct StatusFeatureTests {
    private struct Unreachable: Error {}

    #if os(macOS)
    init() { SnapshotLanguage.pinEnglish() }
    #endif

    @Test("opening the screen loads the status once")
    func loadsOnAppear() async {
        let store = TestStore(initialState: StatusFeature.State()) { StatusFeature() } withDependencies: {
            $0.serverClient.getStatus = { StatusPreviewData.status }
        }
        await store.send(.task) { $0.isLoading = true }
        await store.receive(\.statusResponse.success) {
            $0.isLoading = false
            $0.status = StatusPreviewData.status
        }
    }

    @Test("pull-to-refresh loads again and replaces the status")
    func pullToRefresh() async {
        let fresh = ServerStatus(adapter: .init(state: "connecting"), jobs: [])
        let store = TestStore(initialState: StatusFeature.State(status: StatusPreviewData.status)) { StatusFeature() } withDependencies: {
            $0.serverClient.getStatus = { fresh }
        }
        await store.send(.refresh) { $0.isLoading = true }
        await store.receive(\.statusResponse.success) {
            $0.isLoading = false
            $0.status = fresh
        }
    }

    @Test("an unreachable server shows the error card, Try Again recovers")
    func unreachableThenRetry() async {
        let calls = LockIsolated(0)
        let store = TestStore(initialState: StatusFeature.State()) { StatusFeature() } withDependencies: {
            $0.serverClient.getStatus = {
                let call = calls.withValue { $0 += 1; return $0 }
                if call == 1 { throw Unreachable() }
                return StatusPreviewData.status
            }
        }
        await store.send(.task) { $0.isLoading = true }
        await store.receive(\.statusResponse.failure) {
            $0.isLoading = false
            $0.loadFailed = true
        }
        await store.send(.refresh) { $0.isLoading = true }
        await store.receive(\.statusResponse.success) {
            $0.isLoading = false
            $0.loadFailed = false
            $0.status = StatusPreviewData.status
        }
    }

    @Test("a failed refresh drops the stale status")
    func failedRefreshDropsStatus() async {
        let store = TestStore(initialState: StatusFeature.State(status: StatusPreviewData.status)) { StatusFeature() } withDependencies: {
            $0.serverClient.getStatus = { throw Unreachable() }
        }
        await store.send(.refresh) { $0.isLoading = true }
        await store.receive(\.statusResponse.failure) {
            $0.isLoading = false
            $0.loadFailed = true
            $0.status = nil
        }
    }

    // MARK: - The four states

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("ok: green check, last success and cadence")
    func okState() {
        let job = JobStatus(name: "x", displayName: "X", cadenceMinutes: 10, lastSuccessAt: now.addingTimeInterval(-240), state: .healthy)
        #expect(job.symbolName == "checkmark.circle.fill")
        #expect(job.tint == .green)
        #expect(job.summary(now: now, locale: Locale(identifier: "en_US")) == "Last success 4m ago · every 10 min.")
    }

    @Test("failing: orange triangle, failures, last success, cadence")
    func failingState() {
        let job = JobStatus(name: "x",
                            displayName: "X",
                            cadenceMinutes: 60,
                            lastSuccessAt: now.addingTimeInterval(-3_900),
                            consecutiveFailures: 1,
                            lastError: "timeout",
                            state: .failing)
        #expect(job.symbolName == "exclamationmark.triangle.fill")
        #expect(job.tint == .orange)
        #expect(job.summary(now: now, locale: Locale(identifier: "en_US")).hasPrefix("1 failure in a row · last success "))
        #expect(job.summary(now: now).hasSuffix(" · hourly"))
    }

    @Test("degraded: red octagon, never succeeded when there was no success")
    func degradedState() {
        let job = JobStatus(name: "x", displayName: "X", cadenceMinutes: 1, consecutiveFailures: 3, lastError: "e", state: .degraded)
        #expect(job.symbolName == "xmark.octagon.fill")
        #expect(job.tint == .red)
        #expect(job.summary(now: now) == "3 failures in a row · never succeeded · every minute")
    }

    @Test("never run: dashed circle, gray")
    func neverRunState() {
        let job = JobStatus(name: "x", displayName: "X", cadenceMinutes: 1, state: .neverRun)
        #expect(job.symbolName == "circle.dashed")
        #expect(job.tint == .gray)
        #expect(job.summary(now: now) == "Not run yet · every minute")
    }
}
