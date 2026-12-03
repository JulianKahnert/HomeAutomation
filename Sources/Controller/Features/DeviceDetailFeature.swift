//
//  DeviceDetailFeature.swift
//  ControllerFeatures
//
//  One device with a card per property; opened from the battery list and from an automation's devices.
//

import Charts
import ComposableArchitecture
import Foundation
import HAModels
import Sharing
import SwiftUI

/// The ranges a card offers: a battery lasts months, everything else is looked at for hours or days.
enum PropertyRange: String, CaseIterable, Sendable, Identifiable {
    case hour, day, week, month, quarter, year

    var id: String { rawValue }

    static let batteryRanges: [PropertyRange] = [.month, .quarter, .year]
    static let defaultRanges: [PropertyRange] = [.hour, .day, .week]

    static func options(forValueKind valueKind: String) -> [PropertyRange] {
        valueKind == CharacteristicsType.batterySensor.rawValue ? batteryRanges : defaultRanges
    }

    static func initial(forValueKind valueKind: String) -> PropertyRange {
        valueKind == CharacteristicsType.batterySensor.rawValue ? .quarter : .day
    }

    var duration: TimeInterval {
        switch self {
        case .hour: 3_600
        case .day: 86_400
        case .week: 7 * 86_400
        case .month: 30 * 86_400
        case .quarter: 90 * 86_400
        case .year: 365 * 86_400
        }
    }

    var displayName: String {
        switch self {
        case .hour: String(localized: "1 Hour", bundle: .module)
        case .day: String(localized: "24 Hours", bundle: .module)
        case .week: String(localized: "7 Days", bundle: .module)
        case .month: String(localized: "30 Days", bundle: .module)
        case .quarter: String(localized: "90 Days", bundle: .module)
        case .year: String(localized: "1 Year", bundle: .module)
        }
    }
}

@Reducer
struct PropertyCardFeature: Sendable {

    @ObservableState
    struct State: Equatable, Sendable, Identifiable {
        var property: DeviceProperty
        /// The days a device changed its room, marked in the chart.
        var roomChanges: [Date] = []
        var range: PropertyRange
        var isExpanded: Bool
        var history: [EntityHistoryItem] = []
        var isLoading = false
        /// A reload keeps the shown items until its first page arrives, which replaces them.
        var replacesHistory = false
        var rangeEnd: Date?
        var error: String?

        var id: String { property.id }

        init(property: DeviceProperty, roomChanges: [Date] = [], isExpanded: Bool = false) {
            self.property = property
            self.roomChanges = roomChanges
            self.range = .initial(forValueKind: property.valueKind)
            self.isExpanded = isExpanded
        }

        var isBattery: Bool { property.valueKind == CharacteristicsType.batterySensor.rawValue }
        var characteristicType: CharacteristicsType? { CharacteristicsType(rawValue: property.valueKind) }

        var dateRange: ClosedRange<Date> {
            let end = rangeEnd ?? Date()
            return end.addingTimeInterval(-range.duration)...end
        }
    }

    enum Action: Sendable, BindableAction {
        case binding(BindingAction<State>)
        case historyResponse(Result<EntityHistoryResponse, Error>)
        case allValuesButtonTapped
        case task
        case toggleExpandedButtonTapped
    }

    @Dependency(\.date.now) var now
    @Dependency(\.serverClient) var serverClient

    /// One per card: the cards load side by side and must not cancel each other.
    private struct CancelID: Hashable { let card: String }

    var body: some ReducerOf<Self> {
        BindingReducer()
        Reduce { state, action in
            switch action {
            case .binding(\.range):
                state.history = []
                return load(&state, replacing: false)

            case .binding, .allValuesButtonTapped:
                return .none

            case let .historyResponse(.success(response)):
                state.isLoading = false
                if state.replacesHistory {
                    state.history = response.items
                    state.replacesHistory = false
                } else {
                    state.history.append(contentsOf: response.items)
                }
                state.history.sort { $0.timestamp > $1.timestamp }
                return .none

            case let .historyResponse(.failure(error)):
                state.isLoading = false
                state.error = String(localized: "Failed to load history: \(error.localizedDescription)", bundle: .module)
                return .none

            case .task:
                return load(&state, replacing: true)

            case .toggleExpandedButtonTapped:
                state.isExpanded.toggle()
                return .none
            }
        }
    }

    private func load(_ state: inout State, replacing: Bool) -> Effect<Action> {
        state.isLoading = true
        state.replacesHistory = replacing
        state.error = nil
        state.rangeEnd = now
        let cardID = state.id
        let functionId = state.property.functionId
        let valueKind = state.property.valueKind
        let range = state.dateRange
        return .run { send in
            var cursor: String?
            repeat {
                let response = try await serverClient.getFunctionHistory(functionId, valueKind, range.lowerBound, range.upperBound, cursor, 1000, true)
                await send(.historyResponse(.success(response)))
                cursor = response.nextCursor
            } while cursor != nil
        } catch: { error, send in
            await send(.historyResponse(.failure(error)))
        }
        .cancellable(id: CancelID(card: cardID), cancelInFlight: true)
    }
}

@Reducer
struct DeviceDetailFeature: Sendable {

    /// The property to show on top, opened and expanded.
    struct Focus: Equatable, Sendable {
        var functionId: UUID?
        var valueKind: String
    }

    @ObservableState
    struct State: Equatable, Sendable {
        let deviceId: UUID
        var title: String
        var focus: Focus?
        var detail: DeviceDetail?
        var cards: IdentifiedArrayOf<PropertyCardFeature.State> = []
        /// The single-property view behind "All Values".
        @Presents var property: EntityHistoryDetailFeature.State?
        var isLoading = false
        var error: String?
        @Shared(.batteryThreshold) var threshold: Int = 30

        init(deviceId: UUID, title: String = "", focus: Focus? = nil) {
            self.deviceId = deviceId
            self.title = title
            self.focus = focus
        }
    }

    enum Action: Sendable {
        case cards(IdentifiedActionOf<PropertyCardFeature>)
        case detailResponse(Result<DeviceDetail, Error>)
        case property(PresentationAction<EntityHistoryDetailFeature.Action>)
        case refresh
        case task
    }

    @Dependency(\.serverClient) var serverClient

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case let .cards(.element(id: id, action: .allValuesButtonTapped)):
                guard let card = state.cards[id: id], let type = card.characteristicType else { return .none }
                let title = card.property.functionName.isEmpty ? type.displayName : card.property.functionName
                state.property = EntityHistoryDetailFeature.State(functionId: card.property.functionId, valueKind: type, title: title)
                return .none

            case .cards, .property:
                return .none

            case let .detailResponse(.success(detail)):
                state.isLoading = false
                state.error = nil
                state.title = detail.device.name
                state.detail = detail
                state.cards = Self.cards(for: detail, focus: state.focus, keeping: state.cards)
                return .none

            case let .detailResponse(.failure(error)):
                state.isLoading = false
                state.error = String(localized: "Failed to load device: \(error.localizedDescription)", bundle: .module)
                return .none

            case .refresh, .task:
                state.isLoading = true
                return .run { [id = state.deviceId] send in
                    await send(.detailResponse(Result { try await serverClient.getDevice(id) }))
                }
            }
        }
        .forEach(\.cards, action: \.cards) {
            PropertyCardFeature()
        }
        .ifLet(\.$property, action: \.property) {
            EntityHistoryDetailFeature()
        }
    }

    /// The focused property first and open, then the others by function and kind; a reload keeps the cards it has.
    static func cards(for detail: DeviceDetail, focus: Focus?, keeping existing: IdentifiedArrayOf<PropertyCardFeature.State>) -> IdentifiedArrayOf<PropertyCardFeature.State> {
        let changes = detail.placements.dropFirst().map(\.from)
        func isFocus(_ property: DeviceProperty) -> Bool {
            guard let focus else { return false }
            return property.valueKind == focus.valueKind && (focus.functionId.map { $0 == property.functionId } ?? true)
        }
        let focusIndex = detail.properties.firstIndex(where: isFocus)
        var ordered = detail.properties
        if let focusIndex { ordered.insert(ordered.remove(at: focusIndex), at: 0) }
        var cards = IdentifiedArrayOf<PropertyCardFeature.State>()
        for (index, property) in ordered.enumerated() {
            if var kept = existing[id: property.id] {
                // A refresh brings new values; range, history and a running load stay.
                kept.property = property
                kept.roomChanges = changes
                cards.append(kept)
            } else {
                cards.append(PropertyCardFeature.State(property: property, roomChanges: changes, isExpanded: focusIndex != nil && index == 0))
            }
        }
        return cards
    }
}

struct DeviceDetailView: View {
    @Bindable var store: StoreOf<DeviceDetailFeature>

    var body: some View {
        List {
            if let detail = store.detail {
                Section { header(detail.device) }
                ForEach(store.scope(state: \.cards, action: \.cards)) { cardStore in
                    PropertyCardView(store: cardStore, threshold: store.threshold)
                }
                if !detail.placements.isEmpty {
                    Section(String(localized: "Placements", bundle: .module)) {
                        ForEach(detail.placements.reversed()) { placement in
                            LabeledContent(placement.roomName) {
                                Text(placementText(placement))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            if let error = store.error {
                Section { Text(error).foregroundStyle(.red) }
            }
        }
        .navigationTitle(store.title)
        .navigationDestination(item: $store.scope(state: \.property, action: \.property)) { propertyStore in
            EntityHistoryDetailView(store: propertyStore)
                .navigationTitle(propertyStore.title)
        }
        .refreshable { await store.send(.refresh).finish() }
        .task { await store.send(.task).finish() }
        .overlay {
            if store.isLoading && store.detail == nil { ProgressView() }
        }
    }

    private func header(_ device: DeviceListItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(device.name).font(.title3.weight(.semibold))
            if let room = device.roomName {
                Text(room).foregroundStyle(.secondary)
            }
            if device.isReachable {
                if let lastSeen = device.lastSeen {
                    let since = lastSeen.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated))
                    Text("Reachable · last seen \(since)", bundle: .module).foregroundStyle(.green)
                } else {
                    Text("Reachable", bundle: .module).foregroundStyle(.green)
                }
            } else if let lastSeen = device.lastSeen {
                let since = lastSeen.formatted(.relative(presentation: .numeric, unitsStyle: .wide))
                Text("Not reachable · \(since)", bundle: .module).foregroundStyle(.orange)
            } else {
                Text("Not reachable · no value", bundle: .module).foregroundStyle(.orange)
            }
        }
    }

    private func placementText(_ placement: DevicePlacementInfo) -> String {
        let from = placement.from.formatted(date: .abbreviated, time: .omitted)
        guard let until = placement.until else {
            return String(localized: "since \(from)", bundle: .module)
        }
        return "\(from) – \(until.formatted(date: .abbreviated, time: .omitted))"
    }
}

struct PropertyCardView: View {
    @Bindable var store: StoreOf<PropertyCardFeature>
    let threshold: Int

    var body: some View {
        Section {
            Button {
                store.send(.toggleExpandedButtonTapped)
            } label: {
                HStack {
                    Text(title).foregroundStyle(.primary)
                    Spacer()
                    Text(currentValue).foregroundStyle(.secondary).monospacedDigit()
                    Image(systemName: store.isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)

            if store.isExpanded {
                Picker(String(localized: "Time Range", bundle: .module), selection: $store.range) {
                    ForEach(PropertyRange.options(forValueKind: store.property.valueKind)) { range in
                        Text(range.displayName).tag(range)
                    }
                }
                .pickerStyle(.segmented)
            }
            chart
        }
        .task { await store.send(.task).finish() }
    }

    private var title: String {
        store.property.functionName.isEmpty ? (store.characteristicType?.displayName ?? store.property.valueKind) : store.property.functionName
    }

    private var currentValue: String {
        EntityHistoryItem(timestamp: store.property.timestamp ?? Date(), valueKind: store.property.valueKind, value: store.property.value)
            .localizedValueDescription()
    }

    @ViewBuilder
    private var chart: some View {
        let domain = store.dateRange
        let height: CGFloat = store.isExpanded ? 200 : 70
        if let type = store.characteristicType, store.history.contains(where: { $0.primaryValue != nil }) {
            if store.history.contains(where: { $0.stateValue != nil }) {
                TimelineChart(
                    lanes: [.init(label: title,
                    color: ChartPalette.color(for: type),
                                  intervals: StateIntervals.intervals(items: store.history, isActive: \.stateValue, from: domain.lowerBound, to: domain.upperBound))],
                    domain: domain,
                    marks: store.roomChanges.filter { domain.contains($0) }
                )
                .frame(height: height)
            } else {
                ValueChart(
                    points: store.history.compactMap { item in item.primaryValue.map { (item.timestamp, $0) } },
                    domain: domain,
                    color: ChartPalette.color(for: type),
                    unit: store.isBattery ? "%" : "",
                    threshold: store.isBattery ? (Double(threshold), "\(threshold) %") : nil,
                    marks: store.roomChanges.filter { domain.contains($0) },
                    height: height
                )
            }
        } else if store.isLoading {
            ProgressView().frame(maxWidth: .infinity)
        } else if store.history.isEmpty {
            Text("No history in this time range.", bundle: .module).foregroundStyle(.secondary)
        }
        if store.isExpanded, !store.history.isEmpty {
            Button {
                store.send(.allValuesButtonTapped)
            } label: {
                HStack {
                    Text("All Values", bundle: .module).foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)
        }
    }
}

#Preview {
    NavigationStack {
        DeviceDetailView(
            store: Store(initialState: DeviceDetailFeature.State(deviceId: DevicePreviewData.devices[0].id, title: DevicePreviewData.devices[0].name)) {
                DeviceDetailFeature()
            }
        )
    }
}
