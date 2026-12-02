//
//  DeviceSnapshotTests.swift
//  ControllerTests
//
//  Snapshots of the battery row in the settings, the battery list and the device view, light and dark, at iPhone
//  (402 pt) and Mac (1120 pt) width.
//
//  Re-record: delete the images in __Snapshots__/DeviceSnapshotTests or run
//  `SNAPSHOT_TESTING_RECORD=all swift test --filter DeviceSnapshotTests`.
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
@Suite("Device snapshots", .serialized)
struct DeviceSnapshotTests {
    init() { SnapshotLanguage.pinEnglish() }

    private enum Device: String, CaseIterable {
        case iPhone, mac
        var size: CGSize { self == .iPhone ? CGSize(width: 402, height: 800) : CGSize(width: 700, height: 800) }
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func render(_ content: some View, _ device: Device, _ scheme: ColorScheme, test: String) async {
        let styled = content
            .frame(width: device.size.width, height: device.size.height)
            .background(Color(white: scheme == .dark ? 0.08 : 0.96))
            .environment(\.colorScheme, scheme)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.timeZone, TimeZone(identifier: "Europe/Berlin").unwrapped)
        let view = NSHostingView(rootView: styled)
        view.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        // A List is table-backed and fills its rows on a later run loop pass, so the view lives in a window for a moment.
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: device.size), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.appearance = view.appearance
        view.layoutSubtreeIfNeeded()
        // The loads of the screen run as tasks: let them finish, and give the table its pass.
        try? await Task.sleep(for: .milliseconds(300))
        view.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(500))
        view.layoutSubtreeIfNeeded()
        assertSnapshot(of: view, as: .image(size: device.size, scale: 2, precision: 0.98), named: "\(device.rawValue)-\(scheme == .dark ? "dark" : "light")", testName: test)
    }

    /// Without `lastSeen`: a relative time would change from day to day.
    private var devices: [DeviceListItem] {
        DevicePreviewData.devices.map { item in
            DeviceListItem(id: item.id,
                           name: item.name,
                           category: item.category,
                           functionKinds: item.functionKinds,
                           homeId: item.homeId,
                           homeName: item.homeName,
                           roomId: item.roomId,
                           roomName: item.roomName,
                           zoneNames: item.zoneNames,
                           hasBattery: item.hasBattery,
                           batteryLevel: item.batteryLevel,
                           isReachable: item.isReachable,
                           lastSeen: nil)
        }
    }

    @Test("the battery list with the filter on: weak and unreachable devices by zone and room")
    func batteryListFiltered() async {
        for device in Device.allCases {
            for scheme in [ColorScheme.light, .dark] {
                var state = BatteryListFeature.State()
                state.devices = devices
                state.hasLoaded = true
                state.$threshold.withLock { $0 = 30 }
                let store = Store(initialState: state) { BatteryListFeature() } withDependencies: {
                    $0.serverClient.getDevices = { [devices] in devices }
                }
                await render(NavigationStack { BatteryListView(store: store) }, device, scheme, test: "batteryListFiltered")
            }
        }
    }

    @Test("the battery list with every device")
    func batteryListAll() async {
        for device in Device.allCases {
            var state = BatteryListFeature.State()
            state.devices = devices
            state.hasLoaded = true
            state.onlyWeak = false
            let store = Store(initialState: state) { BatteryListFeature() } withDependencies: {
                $0.serverClient.getDevices = { [devices] in devices }
            }
            await render(NavigationStack { BatteryListView(store: store) }, device, .light, test: "batteryListAll")
        }
    }

    @Test("the device view with the battery card open")
    func deviceView() async {
        for device in Device.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let preview = DevicePreviewData.detail(DevicePreviewData.devices[0].id)
                let detail = DeviceDetail(device: devices[0], properties: preview.properties, placements: [DevicePlacementInfo(roomId: UUID(), roomName: "Flur", from: now.addingTimeInterval(-200 * 86_400), until: nil)])
                var state = DeviceDetailFeature.State(deviceId: detail.device.id,
                                                      title: detail.device.name,
                                                      focus: .init(functionId: nil, valueKind: "batterySensor"))
                state.detail = detail
                state.cards = DeviceDetailFeature.cards(for: detail, focus: state.focus, keeping: [])
                for id in state.cards.ids {
                    state.cards[id: id]?.rangeEnd = now
                }
                state.cards[id: state.cards.ids[0]]?.history = (0..<30).map { day in
                    EntityHistoryItem(timestamp: now.addingTimeInterval(Double(-day) * 86_400), valueKind: "batterySensor", value: .number(Double(60 - day)))
                }
                let batteryHistory = state.cards[id: state.cards.ids[0]]?.history ?? []
                let store = Store(initialState: state) { DeviceDetailFeature().dependency(\.date, .constant(now)) } withDependencies: {
                    $0.serverClient.getDevice = { _ in detail }
                    $0.serverClient.getFunctionHistory = { _, kind, _, _, _, _, _ in
                        EntityHistoryResponse(items: kind == "batterySensor" ? batteryHistory : [], nextCursor: nil)
                    }
                }
                await render(NavigationStack { DeviceDetailView(store: store) }, device, scheme, test: "deviceView")
            }
        }
    }

    @Test("the settings with the battery row and its short text")
    func settings() async {
        for device in Device.allCases {
            var state = SettingsFeature.State()
            state.devices = devices
            state.hasLoadedDevices = true
            state.$batteryThreshold.withLock { $0 = 30 }
            let store = Store(initialState: state) { SettingsFeature() } withDependencies: {
                $0.serverClient.getDevices = { [devices] in devices }
                $0.serverClient.getWindowContentState = { .empty }
                $0.liveActivity.hasActiveActivities = { false }
                $0.liveActivity.stopActivity = { }
                $0.pushNotification.requestAuthorization = { }
            }
            await render(SettingsView(store: store), device, .light, test: "settings")
        }
    }
}
#endif
