//
//  StatusFeature.swift
//  ControllerFeatures
//
//  Settings > Diagnostics > Status: the adapter link and every scheduled job of the server, as one flat list.
//

import ComposableArchitecture
import Foundation
import HAModels
import SwiftUI

@Reducer
struct StatusFeature: Sendable {

    @ObservableState
    struct State: Equatable, Sendable {
        var status: ServerStatus?
        var isLoading = false
        /// `GET /status` did not answer: the screen shows the error card instead of the lists.
        var loadFailed = false
    }

    enum Action: Sendable {
        case refresh
        case statusResponse(Result<ServerStatus, Error>)
        case task
    }

    @Dependency(\.serverClient) var serverClient

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .refresh, .task:
                state.isLoading = true
                return .run { send in
                    await send(.statusResponse(Result { try await serverClient.getStatus() }))
                }

            case let .statusResponse(.success(status)):
                state.isLoading = false
                state.loadFailed = false
                state.status = status
                return .none

            case .statusResponse(.failure):
                state.isLoading = false
                state.loadFailed = true
                state.status = nil
                return .none
            }
        }
    }
}

// MARK: - Presentation rules

extension JobStatus {
    /// "alle 10 Min.", "stündlich", "jede Minute".
    var cadenceText: String {
        switch cadenceMinutes {
        case 1: String(localized: "status.cadence.minute", defaultValue: "every minute", bundle: .module)
        case 60: String(localized: "status.cadence.hour", defaultValue: "hourly", bundle: .module)
        default: String(localized: "every \(cadenceMinutes) min.", bundle: .module)
        }
    }

    var failuresText: String {
        consecutiveFailures == 1
            ? String(localized: "1 failure in a row", bundle: .module)
            : String(localized: "\(consecutiveFailures) failures in a row", bundle: .module)
    }

    var symbolName: String {
        switch state {
        case .healthy: "checkmark.circle.fill"
        case .failing: "exclamationmark.triangle.fill"
        case .degraded, .serverDegraded: "xmark.octagon.fill"
        case .neverRun: "circle.dashed"
        }
    }

    var tint: Color {
        switch state {
        case .healthy: .green
        case .failing: .orange
        case .degraded, .serverDegraded: .red
        case .neverRun: .gray
        }
    }

    /// "Zuletzt erfolgreich vor 7 Min." / "Noch nicht gelaufen", then the cadence, with the failure count in front when it failed.
    func summary(now: Date, locale: Locale = .autoupdatingCurrent) -> String {
        let success = lastSuccessAt.map { date in
            now.timeIntervalSince(date) < 60
                ? String(localized: "just now", bundle: .module)
                : { let formatter = RelativeDateTimeFormatter(); formatter.unitsStyle = .abbreviated; formatter.locale = locale; return formatter.localizedString(for: date, relativeTo: now) }()
        }
        let parts: [String?]
        switch state {
        case .neverRun:
            parts = [String(localized: "Not run yet", bundle: .module), cadenceText]
        case .healthy:
            parts = [success.map { String(localized: "Last success \($0)", bundle: .module) }, cadenceText]
        case .failing, .degraded, .serverDegraded:
            parts = [failuresText,
                     success.map { String(format: String(localized: "status.lastSuccess.format", defaultValue: "last success %@", bundle: .module), $0) } ?? String(localized: "never succeeded", bundle: .module),
                     cadenceText]
        }
        return parts.compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - View

struct StatusView: View {
    let store: StoreOf<StatusFeature>
    /// The reference for "x min. ago"; tests and snapshots pin it.
    var now = Date()

    var body: some View {
        List {
            if store.loadFailed {
                Section { unreachableCard }
            } else if let status = store.status {
                Section(String(localized: "Connection", bundle: .module)) {
                    adapterRow(status.adapter)
                }
                Section(String(localized: "Jobs", bundle: .module)) {
                    ForEach(status.jobs, id: \.name) { job in
                        JobRow(job: job, now: now)
                    }
                }
            }
        }
        .navigationTitle(String(localized: "Status", bundle: .module))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .refreshable { await store.send(.refresh).finish() }
        .task { await store.send(.task).finish() }
        .overlay {
            if store.isLoading && store.status == nil && !store.loadFailed {
                ProgressView()
            }
        }
    }

    private func adapterRow(_ adapter: ServerStatus.Adapter) -> some View {
        LabeledContent {
            Text(adapter.isConnected
                 ? String(localized: "Connected", bundle: .module)
                 : String(localized: "Connecting…", bundle: .module))
                .foregroundStyle(.secondary)
        } label: {
            Label(String(localized: "Adapter", bundle: .module),
                  systemImage: adapter.isConnected ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(.primary, adapter.isConnected ? Color.green : Color.gray)
        }
    }

    private var unreachableCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(String(localized: "Server not reachable", bundle: .module), systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .font(.headline)
            Text("The status could not be loaded. Pull down to refresh.", bundle: .module)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button(String(localized: "Try Again", bundle: .module)) { store.send(.refresh) }
        }
        .padding(.vertical, 4)
    }
}

private struct JobRow: View {
    let job: JobStatus
    let now: Date

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: job.symbolName)
                .foregroundStyle(job.tint)
                .imageScale(.large)
            VStack(alignment: .leading, spacing: 3) {
                Text(job.displayName).font(.headline)
                Text(job.summary(now: now))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if job.state != .healthy && job.state != .neverRun, let error = job.lastError {
                    Text(error)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.vertical, 2)
        .listRowBackground((job.state == .degraded || job.state == .serverDegraded) ? Color.red.opacity(0.15) : nil)
    }
}

/// Preview and test data.
enum StatusPreviewData {
    static let status = ServerStatus(adapter: .init(state: "connected"), jobs: [
        JobStatus(name: "ClockJob", displayName: "Uhrzeit-Takt", cadenceMinutes: 1, lastRunAt: Date(), lastSuccessAt: Date(), state: .healthy),
        JobStatus(name: "OutdoorTemperatureJob",
                  displayName: "Wetter",
                  cadenceMinutes: 60,
                  lastRunAt: Date(),
                  lastSuccessAt: Date().addingTimeInterval(-3600),
                  consecutiveFailures: 1,
                  lastError: "timeout",
                  state: .failing),
        JobStatus(name: "bdr", displayName: "WP-Daten", cadenceMinutes: 1, state: .neverRun),
        JobStatus(name: "gas",
                  displayName: "Gaszähler",
                  cadenceMinutes: 10,
                  lastRunAt: Date(),
                  lastSuccessAt: Date().addingTimeInterval(-2400),
                  consecutiveFailures: 3,
                  lastError: "No reading confirmed 2 times in the last 30 min",
                  state: .degraded)
    ])
}

#Preview {
    NavigationStack {
        StatusView(store: Store(initialState: StatusFeature.State()) { StatusFeature() })
    }
}
