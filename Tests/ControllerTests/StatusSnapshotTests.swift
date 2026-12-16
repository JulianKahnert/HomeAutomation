//
//  StatusSnapshotTests.swift
//  ControllerTests
//
//  The four scenarios of the Status board prototype (variant A, flat list): a problem (gas meter red),
//  all green, a freshly restarted server, an unreachable server. iPhone width, light.
//
//  Re-record: delete the images in __Snapshots__/StatusSnapshotTests or run
//  `SNAPSHOT_TESTING_RECORD=all swift test --filter StatusSnapshotTests`.
//

#if os(macOS)
import AppKit
import ComposableArchitecture
@testable import Controller
import HAModels
import SnapshotTesting
import SwiftUI
import Testing

@MainActor
@Suite("Status snapshots", .serialized)
struct StatusSnapshotTests {
    init() { SnapshotLanguage.pinEnglish() }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let size = CGSize(width: 402, height: 760)

    private func job(_ name: String,
                     _ display: String,
                     every: Int,
                     state: JobStatus.State = .healthy,
                     ago: Int? = 2,
                     failures: Int = 0,
                     error: String? = nil) -> JobStatus {
        JobStatus(name: name,
                  displayName: display,
                  cadenceMinutes: every,
                  lastSuccessAt: state == .neverRun ? nil : ago.map { now.addingTimeInterval(-Double($0) * 60) },
                  consecutiveFailures: failures,
                  lastError: error,
                  state: state)
    }

    private func render(_ state: StatusFeature.State, test: String) async {
        let screen = NavigationStack {
            StatusView(store: Store(initialState: state) { StatusFeature() } withDependencies: {
                // The screen loads on appear: answer like the server the scenario stands for.
                $0.serverClient.getStatus = { [status = state.status] in
                    guard let status else { throw URLError(.cannotConnectToHost) }
                    return status
                }
            }, now: now)
        }
        .frame(width: size.width, height: size.height)
        .background(Color(white: 0.96))
        .environment(\.colorScheme, .light)
        .environment(\.locale, Locale(identifier: "en_US"))
        let view = NSHostingView(rootView: screen)
        view.appearance = NSAppearance(named: .aqua)
        // A List is table-backed and fills its rows on a later run loop pass, so the view lives in a window for a moment.
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.appearance = view.appearance
        view.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(300))
        view.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(500))
        view.layoutSubtreeIfNeeded()
        assertSnapshot(of: view, as: .image(size: size, scale: 2, precision: 0.988), named: "iPhone-light", testName: test)
    }

    @Test("problem: Wetter yellow, Gaszähler red with the full error, Wärmepumpe not run yet")
    func problem() async {
        let jobs = [
            job("ClockJob", "Uhrzeit-Takt", every: 1, ago: 0),
            job("OutdoorTemperatureJob", "Wetter", every: 60, state: .failing, ago: 65, failures: 1, error: "timeout"),
            job("laneBacklog", "Warteschlange", every: 1, ago: 0),
            job("EnergyPriceJob", "Strompreis", every: 15, ago: 7),
            job("bdr", "Wärmepumpe", every: 1, state: .neverRun),
            job("gas",
                "Gaszähler",
                every: 10,
                state: .degraded,
                ago: 40,
                failures: 3,
                error: "Rate too high - Read: 44313.529 - Pre: 44313.321 - Rate: 0.208")
        ]
        await render(.init(status: ServerStatus(adapter: .init(state: "connected"), jobs: jobs)), test: "problem")
    }

    @Test("all green")
    func allGreen() async {
        let jobs = [
            job("ClockJob", "Uhrzeit-Takt", every: 1, ago: 0),
            job("OutdoorTemperatureJob", "Wetter", every: 60, ago: 24),
            job("laneBacklog", "Warteschlange", every: 1, ago: 0),
            job("EnergyPriceJob", "Strompreis", every: 15, ago: 7),
            job("bdr", "Wärmepumpe", every: 1, ago: 0),
            job("gas", "Gaszähler", every: 10, ago: 4)
        ]
        await render(.init(status: ServerStatus(adapter: .init(state: "connected"), jobs: jobs)), test: "allGreen")
    }

    @Test("freshly restarted: adapter connecting, jobs not run yet")
    func restarted() async {
        let jobs = [
            job("ClockJob", "Uhrzeit-Takt", every: 1, ago: 0),
            job("OutdoorTemperatureJob", "Wetter", every: 60, state: .neverRun),
            job("laneBacklog", "Warteschlange", every: 1, state: .neverRun),
            job("EnergyPriceJob", "Strompreis", every: 15, state: .neverRun),
            job("bdr", "Wärmepumpe", every: 1, state: .neverRun),
            job("gas", "Gaszähler", every: 10, state: .neverRun)
        ]
        await render(.init(status: ServerStatus(adapter: .init(state: "connecting"), jobs: jobs)), test: "restarted")
    }

    @Test("server not reachable: error card with Try Again")
    func unreachable() async {
        await render(.init(loadFailed: true), test: "unreachable")
    }
}
#endif
