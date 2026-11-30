//
//  DeviceDetailFeatureTests.swift
//  ControllerTests
//

import ComposableArchitecture
@testable import Controller
import Foundation
import HAModels
import Testing

@MainActor
@Suite("DeviceDetailFeature")
struct DeviceDetailFeatureTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let deviceId = UUID()
    private let batteryFunction = UUID()
    private let motionFunction = UUID()
    private let homeId = UUID(), badId = UUID(), flurId = UUID()

    private var detail: DeviceDetail {
        let device = DeviceListItem(id: deviceId,
                                    name: "Eve Motion",
                                    category: "Sensor",
                                    homeId: homeId,
                                    homeName: "Zuhause",
                                    roomId: nil,
                                    roomName: "Flur",
                                    hasBattery: true,
                                    batteryLevel: 40,
                                    isReachable: true,
                                    lastSeen: now)
        return DeviceDetail(
            device: device,
            properties: [
                DeviceProperty(functionId: motionFunction, functionName: "Bewegung", functionKind: "motionSensor", valueKind: "motionSensor", value: .bool(false), timestamp: now),
                DeviceProperty(functionId: batteryFunction, functionName: "Batterie", functionKind: "battery", valueKind: "batterySensor", value: .number(40), timestamp: now)
            ],
            placements: [DevicePlacementInfo(roomId: badId, roomName: "Bad", from: now.addingTimeInterval(-90 * 86_400), until: now.addingTimeInterval(-10 * 86_400)),
                         DevicePlacementInfo(roomId: flurId, roomName: "Flur", from: now.addingTimeInterval(-10 * 86_400), until: nil)]
        )
    }

    @Test("the battery ranges are 30 days, 90 days and 1 year with 90 as default; others keep 1 hour, 24 hours, 7 days")
    func ranges() {
        #expect(PropertyRange.options(forValueKind: "batterySensor") == [.month, .quarter, .year])
        #expect(PropertyRange.initial(forValueKind: "batterySensor") == .quarter)
        #expect(PropertyRange.options(forValueKind: "motionSensor") == [.hour, .day, .week])
        #expect(PropertyRange.initial(forValueKind: "motionSensor") == .day)
    }

    @Test("coming from the battery list the battery card is first and open")
    func batteryFocus() async {
        let store = TestStore(initialState: DeviceDetailFeature.State(deviceId: deviceId,
                                                                      title: "Eve Motion",
                                                                      focus: .init(functionId: nil, valueKind: "batterySensor"))) {
            DeviceDetailFeature()
        } withDependencies: { [detail, deviceId] in
            $0.serverClient.getDevice = { id in id == deviceId ? detail : detail }
        }
        await store.send(.task) { $0.isLoading = true }
        await store.receive(\.detailResponse.success) {
            $0.isLoading = false
            $0.detail = self.detail
            $0.cards = DeviceDetailFeature.cards(for: self.detail, focus: $0.focus, keeping: [])
        }
        #expect(store.state.cards.map(\.property.valueKind) == ["batterySensor", "motionSensor"])
        #expect(store.state.cards.map(\.isExpanded) == [true, false])
        #expect(store.state.cards.first?.range == .quarter)
    }

    @Test("a tapped property of an automation comes first by function and kind")
    func focusByFunction() {
        let cards = DeviceDetailFeature.cards(for: detail, focus: .init(functionId: motionFunction, valueKind: "motionSensor"), keeping: [])
        #expect(cards.map(\.property.valueKind) == ["motionSensor", "batterySensor"])
        #expect(cards.first?.isExpanded == true)
    }

    @Test("a room change is marked in every card")
    func roomChangeMarks() {
        let cards = DeviceDetailFeature.cards(for: detail, focus: nil, keeping: [])
        #expect(cards.allSatisfy { $0.roomChanges == [now.addingTimeInterval(-10 * 86_400)] })
    }

    @Test("a card loads its history over the function and asks for the value before the range")
    func cardLoadsHistory() async {
        let property = detail.properties[1]
        let asked = LockIsolated<[(UUID, String, Date?, Bool)]>([])
        let item = EntityHistoryItem(timestamp: now.addingTimeInterval(-100), valueKind: "batterySensor", value: .number(40))
        let store = TestStore(initialState: PropertyCardFeature.State(property: property)) {
            PropertyCardFeature()
        } withDependencies: { [now] in
            $0.date.now = now
            $0.serverClient.getFunctionHistory = { function, kind, start, _, _, _, previous in
                asked.withValue { $0.append((function, kind, start, previous)) }
                return EntityHistoryResponse(items: [item], nextCursor: nil)
            }
        }
        await store.send(.task) { [now] in
            $0.isLoading = true
            $0.replacesHistory = true
            $0.rangeEnd = now
        }
        await store.receive(\.historyResponse.success) {
            $0.isLoading = false
            $0.replacesHistory = false
            $0.history = [item]
        }
        #expect(asked.value.count == 1)
        #expect(asked.value[0].0 == batteryFunction)
        #expect(asked.value[0].1 == "batterySensor")
        #expect(asked.value[0].2 == now.addingTimeInterval(-90 * 86_400))
        #expect(asked.value[0].3)
    }

    @Test("a new range empties the history and loads again")
    func rangeChange() async {
        let property = detail.properties[1]
        var state = PropertyCardFeature.State(property: property)
        state.history = [EntityHistoryItem(timestamp: now, valueKind: "batterySensor", value: .number(40))]
        let starts = LockIsolated<[Date?]>([])
        let store = TestStore(initialState: state) { PropertyCardFeature() } withDependencies: { [now] in
            $0.date.now = now
            $0.serverClient.getFunctionHistory = { _, _, start, _, _, _, _ in
                starts.withValue { $0.append(start) }
                return EntityHistoryResponse(items: [], nextCursor: nil)
            }
        }
        await store.send(.binding(.set(\.range, .year))) { [now] in
            $0.range = .year
            $0.history = []
            $0.isLoading = true
            $0.rangeEnd = now
        }
        await store.receive(\.historyResponse.success) { $0.isLoading = false }
        #expect(starts.value == [now.addingTimeInterval(-365 * 86_400)])
    }
}
