//
//  BatteryListFeature.swift
//  ControllerFeatures
//
//  Settings > Diagnostics > Batteries: all devices by zone and room, the weak and unreachable ones by default.
//

import ComposableArchitecture
import Foundation
import HAModels
import Sharing
import SwiftUI

/// The pure rules of the list: what is weak, how devices are grouped and sorted.
enum BatteryRules {
    static let thresholds = Array(stride(from: 10, through: 50, by: 5))

    /// A device needs attention: not reachable, or its battery is below the threshold.
    static func needsAttention(_ device: DeviceListItem, threshold: Int) -> Bool {
        guard device.hasBattery else { return false }
        if !device.isReachable { return true }
        return (device.batteryLevel ?? 0) < threshold
    }

    /// "5 schwach" or "Alle in Ordnung".
    static func summary(_ devices: [DeviceListItem], threshold: Int) -> String {
        let weak = devices.filter { needsAttention($0, threshold: threshold) }.count
        return weak == 0
            ? String(localized: "All OK", bundle: .module)
            : String(localized: "\(weak) weak", bundle: .module)
    }

    /// Unreachable first, then ascending by level, devices without a battery last; the name settles ties.
    static func sorted(_ devices: [DeviceListItem]) -> [DeviceListItem] {
        func rank(_ device: DeviceListItem) -> Int {
            if !device.hasBattery { return 2 }
            return device.isReachable ? 1 : 0
        }
        return devices.sorted { lhs, rhs in
            (rank(lhs), lhs.batteryLevel ?? 0, lhs.name) < (rank(rhs), rhs.batteryLevel ?? 0, rhs.name)
        }
    }

    struct Room: Equatable, Identifiable {
        let name: String
        let devices: [DeviceListItem]
        var id: String { name }
    }

    /// A zone heading with its rooms, `zone == nil` for "Ohne Zone". The devices HomeKit keeps in its default room
    /// have a section of their own at the very end (`isDefaultRoom`), never under "Ohne Zone".
    struct ZoneSection: Equatable, Identifiable {
        let zone: String?
        let rooms: [Room]
        var isDefaultRoom = false
        var id: String { isDefaultRoom ? "\u{0}default" : zone ?? "" }
    }

    struct HomeSection: Equatable, Identifiable {
        let homeId: UUID
        let homeName: String
        let zones: [ZoneSection]
        var id: UUID { homeId }
    }

    static let defaultRoomName = String(localized: "Default Room", bundle: .module)

    /// Zones by name, the rooms in them by name; a room of several zones stands under each; rooms without a zone come
    /// last. Homes are separate sections by name. Rooms without a hit are left out.
    static func sections(_ devices: [DeviceListItem]) -> [HomeSection] {
        Dictionary(grouping: devices, by: \.homeId).map { homeId, homeDevices in
            var byZone: [String?: [String: [DeviceListItem]]] = [:]
            var inDefaultRoom: [DeviceListItem] = []
            for device in homeDevices {
                guard let room = device.roomName else { inDefaultRoom.append(device); continue }
                let zones: [String?] = device.zoneNames.isEmpty ? [nil] : device.zoneNames
                for zone in zones { byZone[zone, default: [:]][room, default: []].append(device) }
            }
            let zones = byZone
                .sorted { lhs, rhs in
                    switch (lhs.key, rhs.key) {
                    case let (left?, right?): return left < right
                    case (nil, _?): return false
                    case (_?, nil): return true
                    case (nil, nil): return false
                    }
                }
                .map { zone, rooms in
                    ZoneSection(zone: zone, rooms: rooms.sorted { $0.key < $1.key }.map { Room(name: $0.key, devices: sorted($0.value)) })
                }
            let defaultSection = inDefaultRoom.isEmpty ? [] : [
                ZoneSection(zone: nil, rooms: [Room(name: defaultRoomName, devices: sorted(inDefaultRoom))], isDefaultRoom: true)
            ]
            return HomeSection(homeId: homeId, homeName: homeDevices[0].homeName, zones: zones + defaultSection)
        }
        .sorted { ($0.homeName, $0.homeId.uuidString) < ($1.homeName, $1.homeId.uuidString) }
    }
}

@Reducer
struct BatteryListFeature: Sendable {

    @ObservableState
    struct State: Equatable, Sendable {
        var devices: [DeviceListItem] = []
        var hasLoaded = false
        var isLoading = false
        var error: String?
        /// Only the weak and unreachable devices; on by default.
        var onlyWeak = true
        @Shared(.batteryThreshold) var threshold: Int = 30

        var shownDevices: [DeviceListItem] {
            onlyWeak ? devices.filter { BatteryRules.needsAttention($0, threshold: threshold) } : devices
        }

        var sections: [BatteryRules.HomeSection] { BatteryRules.sections(shownDevices) }

        /// The filter is on and nothing needs attention.
        var allAreFine: Bool { hasLoaded && onlyWeak && shownDevices.isEmpty && !devices.isEmpty }
    }

    enum Action: Sendable, BindableAction {
        case binding(BindingAction<State>)
        case delegate(Delegate)
        case deviceTapped(DeviceListItem)
        case devicesResponse(Result<[DeviceListItem], Error>)
        case refresh
        case showAllButtonTapped
        case task

        @CasePathable
        enum Delegate: Sendable {
            case deviceSelected(DeviceListItem)
        }
    }

    @Dependency(\.serverClient) var serverClient

    var body: some ReducerOf<Self> {
        BindingReducer()
        Reduce { state, action in
            switch action {
            case .binding, .delegate:
                return .none

            case let .deviceTapped(device):
                return .send(.delegate(.deviceSelected(device)))

            case let .devicesResponse(.success(devices)):
                state.isLoading = false
                state.hasLoaded = true
                state.error = nil
                state.devices = devices
                return .none

            case let .devicesResponse(.failure(error)):
                state.isLoading = false
                state.error = String(localized: "Failed to load devices: \(error.localizedDescription)", bundle: .module)
                return .none

            case .refresh, .task:
                state.isLoading = true
                return .run { send in
                    await send(.devicesResponse(Result { try await serverClient.getDevices() }))
                }

            case .showAllButtonTapped:
                state.onlyWeak = false
                return .none
            }
        }
    }
}

struct BatteryListView: View {
    @Bindable var store: StoreOf<BatteryListFeature>

    var body: some View {
        List {
            ForEach(roomSections) { section in
                Section {
                    ForEach(section.devices) { device in
                        Button {
                            store.send(.deviceTapped(device))
                        } label: {
                            BatteryRow(device: device, threshold: store.threshold)
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text(section.title)
                }
            }
            if let error = store.error {
                Section { Text(error).foregroundStyle(.red) }
            }
        }
        #if os(iOS)
        .listSectionSpacing(.compact)
        #endif
        .navigationTitle(String(localized: "Batteries", bundle: .module))
        .refreshable { await store.send(.refresh).finish() }
        .task { await store.send(.task).finish() }
        .overlay {
            if store.isLoading && !store.hasLoaded {
                ProgressView()
            } else if store.allAreFine {
                ContentUnavailableView {
                    Label(String(localized: "All batteries are fine", bundle: .module), systemImage: "battery.100")
                } actions: {
                    Button(String(localized: "Show All", bundle: .module)) { store.send(.showAllButtonTapped) }
                }
            }
        }
        .toolbar {
            ToolbarItem {
                Menu {
                    Toggle(String(localized: "Weak Batteries Only", bundle: .module), isOn: $store.onlyWeak)
                    Picker(String(localized: "Threshold", bundle: .module), selection: $store.threshold) {
                        ForEach(BatteryRules.thresholds, id: \.self) { Text("\($0) %").tag($0) }
                    }
                } label: {
                    Label(String(localized: "Filter", bundle: .module),
                          systemImage: store.onlyWeak ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
            }
        }
    }

    /// One section per room and zone; a room of several zones has a section under each, so the id carries the zone.
    private struct RoomSection: Identifiable {
        let id: String
        let title: String
        let devices: [DeviceListItem]
    }

    /// "Zone · Room", with the home in front when there is more than one; a room without a zone stands alone.
    private var roomSections: [RoomSection] {
        let showsHome = store.sections.count > 1
        return store.sections.flatMap { home in
            home.zones.flatMap { zone in
                zone.rooms.map { room in
                    let zoneName = zone.isDefaultRoom ? nil : zone.zone
                    let title = [showsHome ? home.homeName : nil, zoneName, room.name].compactMap { $0 }.joined(separator: " · ")
                    return RoomSection(id: "\(home.id)/\(zone.id)/\(room.id)", title: title, devices: room.devices)
                }
            }
        }
    }
}

/// One device: symbol, name, subtitle and the level. A warning stays on one line.
struct BatteryRow: View {
    let device: DeviceListItem
    let threshold: Int

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: device.hasBattery ? batterySymbol : "bolt.fill")
                .foregroundStyle(symbolColor)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name).lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(device.isReachable ? Color.secondary : Color.orange)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if device.hasBattery {
                Text(device.batteryLevel.map { "\($0) %" } ?? String(localized: "No Value", bundle: .module))
                    .foregroundStyle(.secondary)
                    .opacity(device.isReachable ? 1 : 0.5)
                    .monospacedDigit()
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .opacity(device.hasBattery ? 1 : 0.5)
        .contentShape(Rectangle())
    }

    private var subtitle: String {
        guard device.hasBattery else { return String(localized: "No Battery", bundle: .module) }
        guard device.isReachable else {
            guard let lastSeen = device.lastSeen else { return String(localized: "Not reachable", bundle: .module) }
            let since = lastSeen.formatted(.relative(presentation: .numeric, unitsStyle: .wide))
            return String(localized: "Not reachable · \(since)", bundle: .module)
        }
        return device.category
    }

    private var batterySymbol: String {
        switch device.batteryLevel ?? 0 {
        case ..<10: "battery.0"
        case ..<40: "battery.25"
        case ..<65: "battery.50"
        case ..<90: "battery.75"
        default: "battery.100"
        }
    }

    private var symbolColor: Color {
        guard let level = device.batteryLevel else { return .secondary }
        if level < 10 { return .red }
        return level < threshold ? .orange : .secondary
    }
}

#Preview {
    NavigationStack {
        BatteryListView(
            store: Store(initialState: BatteryListFeature.State()) {
                BatteryListFeature()
            }
        )
    }
}
