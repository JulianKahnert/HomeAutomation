//
//  DeviceNavigationTests.swift
//  ControllerTests
//
//  How the battery list and the devices of an automation reach the device view.
//

import ComposableArchitecture
@testable import Controller
import Foundation
import HAModels
import Testing

@MainActor
@Suite("Device navigation")
struct DeviceNavigationTests {
    private static let deviceId = UUID()
    private let device = DeviceListItem(id: Self.deviceId,
                                        name: "Eve Motion",
                                        category: "Sensor",
                                        homeId: UUID(),
                                        homeName: "Zuhause",
                                        roomId: nil,
                                        roomName: "Flur",
                                        hasBattery: true,
                                        batteryLevel: 12,
                                        isReachable: true,
                                        lastSeen: nil)
    private static let motionFunction = UUID()
    private static let orphanFunction = UUID()
    private var motion: AutomationProperty {
        AutomationProperty(functionId: Self.motionFunction, deviceId: device.id, deviceName: "Eve Motion", roomName: "Flur", valueKind: "motionSensor")
    }
    private var orphan: AutomationProperty {
        AutomationProperty(functionId: Self.orphanFunction, deviceId: nil, deviceName: "Alter Sensor", roomName: "Flur", valueKind: "temperatureSensor")
    }

    @Test("the settings row shows the short text once the devices are loaded")
    func settingsShortText() async {
        let store = TestStore(initialState: SettingsFeature.State()) { SettingsFeature() }
        store.state.$batteryThreshold.withLock { $0 = 30 }
        #expect(!store.state.hasLoadedDevices)
        await store.send(.devicesResponse(.success([device]))) {
            $0.devices = [self.device]
            $0.hasLoadedDevices = true
        }
        #expect(BatteryRules.summary(store.state.devices, threshold: store.state.batteryThreshold) == "1 weak")
    }

    @Test("a device of the battery list opens its view with the battery on top")
    func batteryListOpensDevice() async {
        var state = SettingsFeature.State()
        state.path = StackState([.batteries(BatteryListFeature.State())])
        let store = TestStore(initialState: state) { SettingsFeature() }
        let id = store.state.path.ids[0]

        await store.send(.path(.element(id: id, action: .batteries(.delegate(.deviceSelected(device)))))) {
            $0.path.append(.device(DeviceDetailFeature.State(deviceId: self.device.id,
                                                             title: "Eve Motion",
                                                             focus: .init(functionId: nil, valueKind: "batterySensor"))))
        }
    }

    @Test("a tapped property of an automation asks for the device view")
    func automationOpensDevice() async {
        let info = AutomationInfo(name: "Night", isActive: true, isRunning: false, type: "MotionAtNight", properties: [motion])
        let store = TestStore(initialState: AutomationDetails.State(automation: Shared(value: info))) {
            AutomationDetails()
        }
        await store.send(.propertyTapped(motion))
        await store.receive(\.delegate.openDevice)
    }

    @Test("a property of a function without a device falls back to the single-property view")
    func orphanFallsBack() async {
        let info = AutomationInfo(name: "Night", isActive: true, isRunning: false, type: "MotionAtNight", properties: [orphan])
        let store = TestStore(initialState: AutomationDetails.State(automation: Shared(value: info))) {
            AutomationDetails()
        }
        await store.send(.propertyTapped(orphan))
        await store.receive(\.delegate.openProperty)
    }

    @Test("the automations stack pushes the device view with the property on top")
    func automationsStackPushesDevice() async {
        let info = AutomationInfo(name: "Night", isActive: true, isRunning: false, type: "MotionAtNight", properties: [motion])
        var state = AutomationsFeature.State()
        state.path = StackState([.details(AutomationDetails.State(automation: Shared(value: info)))])
        let store = TestStore(initialState: state) { AutomationsFeature() }
        let id = store.state.path.ids[0]

        await store.send(.path(.element(id: id, action: .details(.delegate(.openDevice(motion)))))) {
            $0.path.append(.device(DeviceDetailFeature.State(deviceId: self.device.id,
                                                             title: "Eve Motion",
                                                             focus: .init(functionId: self.motion.functionId, valueKind: "motionSensor"))))
        }
    }

    @Test("the automations stack pushes the single-property view for a function without a device")
    func automationsStackPushesProperty() async {
        let info = AutomationInfo(name: "Night", isActive: true, isRunning: false, type: "MotionAtNight", properties: [orphan])
        var state = AutomationsFeature.State()
        state.path = StackState([.details(AutomationDetails.State(automation: Shared(value: info)))])
        let store = TestStore(initialState: state) { AutomationsFeature() }
        let id = store.state.path.ids[0]

        await store.send(.path(.element(id: id, action: .details(.delegate(.openProperty(orphan)))))) {
            $0.path.append(.entity(EntityHistoryDetailFeature.State(functionId: self.orphan.functionId,
                                                                    valueKind: .temperatureSensor,
                                                                    title: "Alter Sensor (Flur)")))
        }
    }

    @Test("All Values opens the single-property view of the function")
    func allValuesOpensThePropertyView() async {
        let property = DeviceProperty(functionId: motion.functionId,
                                      functionName: "Bewegung",
                                      functionKind: "motionSensor",
                                      valueKind: "motionSensor",
                                      value: .bool(true),
                                      timestamp: nil)
        let detail = DeviceDetail(device: device, properties: [property], placements: [])
        var state = DeviceDetailFeature.State(deviceId: device.id, title: "Eve Motion")
        state.detail = detail
        state.cards = DeviceDetailFeature.cards(for: detail, focus: nil, keeping: [])
        let store = TestStore(initialState: state) { DeviceDetailFeature() }
        let cardID = store.state.cards[0].id

        await store.send(.cards(.element(id: cardID, action: .allValuesButtonTapped))) {
            $0.property = EntityHistoryDetailFeature.State(functionId: self.motion.functionId, valueKind: .motionSensor, title: "Bewegung")
        }
    }
}
