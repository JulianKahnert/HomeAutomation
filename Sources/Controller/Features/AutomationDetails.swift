//
//  AutomationDetails.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 19.11.25.
//

import ComposableArchitecture
import Foundation
import HAModels
import ServerClient
import Sharing
import SwiftUI

@Reducer
struct AutomationDetails: Sendable {

    // MARK: - State

    @ObservableState
    struct State: Equatable, Sendable {
        @Shared var automation: AutomationInfo
        var isLoading = false
        var error: String?
        /// Last 24 hours, newest first.
        var runs: [AutomationRun] = []
        /// Property histories of the debug chart, only loaded for `MotionAtNight`.
        var histories: [PropertyHistory] = []
        var end = Date()
        @Shared(.homeLocations) var homeLocations

        /// The location of the home the automation works in (the home of its first property).
        var location: Location? {
            guard let home = automation.properties.compactMap(\.homeName).first else { return nil }
            return homeLocations.first { $0.home.name == home }?.location
        }

        var isMotionAtNight: Bool { automation.type == "MotionAtNight" }
        var start: Date { end.addingTimeInterval(-86400) }
    }

    enum Action: Sendable {
        case automationsResponse(Result<[AutomationInfo], Error>)
        case historiesResponse(Result<[PropertyHistory], Error>)
        case locationResponse(Result<[HomeLocation], Error>)
        case runsResponse(Result<[AutomationRun], Error>)
        case task
        case stopAutomation
        case updateIsActive(Bool)
        case propertyTapped(AutomationProperty)
        case delegate(Delegate)
        case isActiveOperationResponse(requested: Bool, Result<Void, Error>)
        case stopOperationResponse(Result<Void, Error>)
    }

    @CasePathable
    enum Delegate: Sendable {
        /// The device behind the tapped property; the property to show on top is the tapped one.
        case openDevice(AutomationProperty)
        /// The property has no device (an orphaned function): show the single-property view.
        case openProperty(AutomationProperty)
    }

    @Dependency(\.continuousClock) var clock
    @Dependency(\.date.now) var now
    @Dependency(\.serverClient) var serverClient

    private enum CancelID { case reload }

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case let .automationsResponse(.success(automations)):
                if let reloaded = automations.first(where: { $0.name == state.automation.name }) {
                    state.$automation.withLock { $0 = reloaded }
                }
                return .none

            case .automationsResponse(.failure):
                // The next visit shows what the server has; nothing to tell the user about a courtesy reload.
                return .none

            case let .historiesResponse(.success(histories)):
                state.histories = histories
                return .none

            case let .locationResponse(.success(locations)):
                state.$homeLocations.withLock { $0 = locations }
                return .none

            case let .historiesResponse(.failure(error)), let .locationResponse(.failure(error)):
                state.error = String(localized: "Failed to load chart data: \(error.localizedDescription)", bundle: .module)
                return .none

            case let .runsResponse(.success(runs)):
                state.runs = runs
                return .none

            case let .runsResponse(.failure(error)):
                state.error = String(localized: "Failed to load runs: \(error.localizedDescription)", bundle: .module)
                return .none

            case .task:
                return load(&state)

            case let .propertyTapped(property):
                return .send(.delegate(property.deviceId == nil ? .openProperty(property) : .openDevice(property)))

            case .delegate:
                return .none

            case .stopAutomation:
                state.error = nil
                state.isLoading = true
                return .run { [name = state.automation.name] send in
                    await send(.stopOperationResponse(
                        Result { try await serverClient.stop(name) }
                    ))
                }

            case .updateIsActive(let isActive):
                state.error = nil
                state.isLoading = true
                return .run { [name = state.automation.name] send in
                    await send(.isActiveOperationResponse(
                        requested: isActive,
                        Result {
                            if isActive {
                                try await serverClient.activate(name)
                            } else {
                                try await serverClient.deactivate(name)
                            }
                        }
                    ))
                }

            case let .isActiveOperationResponse(requested, .success):
                state.$automation.withLock { $0.isActive = requested }
                state.isLoading = false
                return .none

            case let .isActiveOperationResponse(requested, .failure(error)) where error as? ServerClientError == .busy:
                // Queued, not refused: keep what the user asked for.
                state.isLoading = false
                state.$automation.withLock { $0.isActive = requested }
                return reloadLater()

            case let .isActiveOperationResponse(_, .failure(error)):
                state.isLoading = false
                state.error = String(localized: "Failed to change \(state.automation.name): \(error.localizedDescription)", bundle: .module)
                return .none

            case .stopOperationResponse(.success):
                state.isLoading = false
                state.$automation.withLock { $0.isRunning = false }
                return load(&state)

            case let .stopOperationResponse(.failure(error)) where error as? ServerClientError == .busy:
                // Queued, not refused: the reload shows whether the automation has stopped.
                state.isLoading = false
                return reloadLater()

            case let .stopOperationResponse(.failure(error)):
                state.isLoading = false
                state.error = String(localized: "Failed to stop \(state.automation.name): \(error.localizedDescription)", bundle: .module)
                return .none
            }
        }
    }

    /// The runs and, for `MotionAtNight`, the debug chart of the last 24 hours.
    private func load(_ state: inout State) -> Effect<Action> {
        state.end = now
        return .merge(
            state.automation.recordsRuns ? .run { [name = state.automation.name, start = state.start] send in
                await send(.runsResponse(Result {
                    try await serverClient.getRuns(name, start, nil, nil)
                }))
            } : .none,
            state.isMotionAtNight ? loadDebugChart(state) : .none
        )
    }

    /// Asks the server for the automation again after a short delay, e.g. when it queued a change.
    private func reloadLater() -> Effect<Action> {
        .run { send in
            try await clock.sleep(for: .seconds(5))
            await send(.automationsResponse(Result { try await serverClient.getAutomations() }))
        }
        .cancellable(id: CancelID.reload, cancelInFlight: true)
    }

    /// One history request per property of the automation that the chart draws.
    private func loadDebugChart(_ state: State) -> Effect<Action> {
        let properties = state.automation.properties.filter { PropertyHistory.isDrawn($0) }
        let start = state.start
        let end = state.end
        let hasLocation = state.location != nil
        return .run { send in
            if !hasLocation {
                await send(.locationResponse(Result { try await serverClient.getHomeLocations() }))
            }
            await send(.historiesResponse(Result {
                var histories: [PropertyHistory] = []
                for property in properties {
                    var items: [EntityHistoryItem] = []
                    var cursor: String?
                    repeat {
                        let page = try await serverClient.getFunctionHistory(property.functionId, property.valueKind, start, end, cursor, 1000, true)
                        items += page.items
                        cursor = page.nextCursor
                    } while cursor != nil
                    histories.append(PropertyHistory(property: property, items: items))
                }
                return histories
            }))
        }
    }
}

/// The history of one property of an automation, newest first.
struct PropertyHistory: Sendable, Equatable {
    let property: AutomationProperty
    let items: [EntityHistoryItem]

    var characteristicType: CharacteristicsType? { CharacteristicsType(rawValue: property.valueKind) }

    /// The kinds the debug chart of an automation draws.
    static func isDrawn(_ property: AutomationProperty) -> Bool {
        [CharacteristicsType.switcher, .motionSensor, .lightSensor].map(\.rawValue).contains(property.valueKind)
    }
}

struct AutomationDetailView: View {
    @Bindable var store: StoreOf<AutomationDetails>

    var body: some View {
        Form {
            Section {
                LabeledContent(String(localized: "Automation type", bundle: .module), value: store.automation.typeLabel)
                LabeledContent(String(localized: "Trigger", bundle: .module), value: store.automation.triggerDescription)
                Toggle(String(localized: "Active", bundle: .module), isOn: Binding(
                    get: { store.automation.isActive },
                    set: { store.send(.updateIsActive($0)) }
                ))
                .disabled(store.isLoading)
                if store.automation.isRunning {
                    Button(String(localized: "Stop", bundle: .module), role: .destructive) {
                        store.send(.stopAutomation)
                    }
                    .disabled(store.isLoading)
                }
            } footer: {
                if let error = store.error {
                    Text(error)
                        .foregroundStyle(Color.red)
                }
            }

            if !store.automation.properties.isEmpty {
                Section(String(localized: "Devices", bundle: .module)) {
                    ForEach(store.automation.properties) { property in
                        Button {
                            store.send(.propertyTapped(property))
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(property.deviceName)
                                    Text(property.kindInRoom)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Section {
                ForEach(store.runs) { run in
                    NavigationLink(state: AutomationsPath.State.run(RunDetailFeature.State(run: run))) {
                        RunRow(run: run, showsAutomationName: false)
                    }
                }
            } header: {
                Text("Runs", bundle: .module)
            } footer: {
                if !store.automation.recordsRuns {
                    Text("Runs are not recorded for this automation.", bundle: .module)
                } else if store.runs.isEmpty {
                    Text("No runs in the last 24 hours.", bundle: .module)
                } else {
                    Text("Shows the last 24 hours.", bundle: .module)
                }
            }

            if store.isMotionAtNight {
                motionAtNightSection
            }
        }
        .task { await store.send(.task).finish() }
    }
}

extension AutomationDetailView {
    private var motionAtNightSection: some View {
        let nights = store.location.map {
            StateIntervals.nights(in: DateInterval(start: store.start, end: store.end), latitude: $0.latitude, longitude: $0.longitude)
        } ?? []
        let lanes = store.histories.compactMap { history -> TimelineChart.Lane? in
            guard let type = history.characteristicType, [.switcher, .motionSensor].contains(type) else { return nil }
            return TimelineChart.Lane(
                label: history.property.displayName,
                color: ChartPalette.color(for: type),
                intervals: StateIntervals.intervals(items: history.items, isActive: \.stateValue, from: store.start, to: store.end),
                kind: type.displayName
            )
        }
        let lux = store.histories
            .filter { $0.characteristicType == .lightSensor }
            .flatMap(\.items)
            .compactMap { item in item.illuminanceInLux.map { (date: item.timestamp, value: $0) } }
            .sorted { $0.date < $1.date }
        return Section {
            TimelineChart(lanes: lanes, domain: store.start...store.end, nights: nights)
            ValueChart(
                points: lux,
                domain: store.start...store.end,
                color: ChartPalette.color(for: .lightSensor),
                unit: "lx",
                isLogarithmic: true,
                threshold: (MotionAtNightConstants.thresholdInLux, String(localized: "Threshold \(Int(MotionAtNightConstants.thresholdInLux)) lx", bundle: .module)),
                bands: nights
            )
        } header: {
            Text("Trigger Conditions", bundle: .module)
        } footer: {
            Text("Last 24 hours. Grey: sun below the horizon. Motion below the threshold turns the lights on.", bundle: .module)
        }
    }
}

#Preview {
    NavigationStack {
        AutomationDetailView(
            store: Store(
                initialState: AutomationDetails.State(
                    automation: Shared(value: AutomationInfo(
                        name: "Test Automation",
                        isActive: true,
                        isRunning: true,
                        type: "MotionAtNight"
                    ))
                )
            ) {
                AutomationDetails()
            }
        )
    }
}
