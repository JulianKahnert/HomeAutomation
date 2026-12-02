//
//  BatteryListFeatureTests.swift
//  ControllerTests
//

import ComposableArchitecture
@testable import Controller
import Foundation
import HAModels
import Testing

@MainActor
@Suite("BatteryListFeature")
struct BatteryListFeatureTests {
    private let home = UUID()

    private func device(_ name: String,
                        room: String? = "Bad",
                        zones: [String] = ["EG"],
                        level: Int? = 80,
                        hasBattery: Bool = true,
                        reachable: Bool = true,
                        homeId: UUID? = nil,
                        homeName: String = "Zuhause") -> DeviceListItem {
        DeviceListItem(id: UUID(),
                       name: name,
                       category: "Sensor",
                       homeId: homeId ?? home,
                       homeName: homeName,
                       roomId: nil,
                       roomName: room,
                       zoneNames: zones,
                       hasBattery: hasBattery,
                       batteryLevel: level,
                       isReachable: reachable,
                       lastSeen: nil)
    }

    @Test("inside a room: unreachable first, then ascending by level, devices without battery last")
    func sortInRoom() {
        let devices = [device("Lampe", level: nil, hasBattery: false), device("B", level: 50), device("A", level: 20),
                       device("Stumm", level: 90, reachable: false)]
        #expect(BatteryRules.sorted(devices).map(\.name) == ["Stumm", "A", "B", "Lampe"])
    }

    @Test("zones by name, rooms by name, a room in two zones under each, rooms without zone last")
    func grouping() {
        let devices = [device("1", room: "Flur", zones: ["OG", "EG"]), device("2", room: "Bad", zones: ["EG"]),
                       device("3", room: "Garage", zones: []), device("4", room: nil, zones: [])]
        let sections = BatteryRules.sections(devices)
        #expect(sections.count == 1)
        #expect(sections[0].zones.map(\.zone) == ["EG", "OG", nil, nil])
        #expect(sections[0].zones.map(\.isDefaultRoom) == [false, false, false, true])
        #expect(sections[0].zones[0].rooms.map(\.name) == ["Bad", "Flur"])
        #expect(sections[0].zones[1].rooms.map(\.name) == ["Flur"])
        #expect(sections[0].zones[2].rooms.map(\.name) == ["Garage"], "the default room is not under No Zone")
        #expect(sections[0].zones[3].rooms.map(\.name) == [BatteryRules.defaultRoomName])
    }

    @Test("two homes are separate sections")
    func twoHomes() {
        let other = UUID()
        let sections = BatteryRules.sections([device("1"), device("2", homeId: other, homeName: "Ferienhaus")])
        #expect(sections.map(\.homeName) == ["Ferienhaus", "Zuhause"])
    }

    @Test("weak means below the threshold or unreachable; no battery never needs attention")
    func attention() {
        #expect(BatteryRules.needsAttention(device("a", level: 29), threshold: 30))
        #expect(!BatteryRules.needsAttention(device("a", level: 30), threshold: 30))
        #expect(BatteryRules.needsAttention(device("a", level: 99, reachable: false), threshold: 30))
        #expect(BatteryRules.needsAttention(device("a", level: nil, reachable: false), threshold: 30))
        #expect(!BatteryRules.needsAttention(device("a", level: nil, hasBattery: false), threshold: 30))
    }

    @Test("the short text counts weak devices with the same threshold")
    func summary() {
        let devices = [device("a", level: 10), device("b", level: 80), device("c", level: 40, reachable: false)]
        #expect(BatteryRules.summary(devices, threshold: 30) == "2 weak")
        #expect(BatteryRules.summary(devices, threshold: 10) == "1 weak")
        #expect(BatteryRules.summary([device("b", level: 80)], threshold: 30) == "All OK")
    }

    @Test("the filter is on by default and hides rooms without a hit")
    func filterByDefault() async {
        let schwach = device("Schwach", room: "Bad", level: 5)
        let fine = device("Gut", room: "Küche", level: 90)
        let store = TestStore(initialState: BatteryListFeature.State()) {
            BatteryListFeature()
        } withDependencies: {
            $0.serverClient.getDevices = { [schwach, fine] in [schwach, fine] }
        }
        store.state.$threshold.withLock { $0 = 30 }

        await store.send(.task) { $0.isLoading = true }
        await store.receive(\.devicesResponse.success) {
            $0.isLoading = false
            $0.hasLoaded = true
            $0.devices = [schwach, fine]
        }
        #expect(store.state.sections.flatMap(\.zones).flatMap(\.rooms).map(\.name) == ["Bad"])
    }

    @Test("a lower threshold shrinks the list, show all lifts the filter")
    func thresholdAndShowAll() async {
        var state = BatteryListFeature.State()
        state.devices = [device("a", level: 25), device("b", level: 45)]
        state.hasLoaded = true
        let store = TestStore(initialState: state) { BatteryListFeature() }
        store.state.$threshold.withLock { $0 = 50 }
        #expect(store.state.shownDevices.count == 2)
        store.state.$threshold.withLock { $0 = 30 }
        #expect(store.state.shownDevices.map(\.name) == ["a"])
        store.state.$threshold.withLock { $0 = 10 }
        #expect(store.state.allAreFine)

        await store.send(.showAllButtonTapped) { $0.onlyWeak = false }
        #expect(store.state.shownDevices.count == 2)
        #expect(!store.state.allAreFine)
    }

    @Test("tapping a device tells the parent")
    func tapNavigates() async {
        let tapped = device("a", level: 5)
        let store = TestStore(initialState: BatteryListFeature.State()) { BatteryListFeature() }
        await store.send(.deviceTapped(tapped))
        await store.receive(\.delegate.deviceSelected)
    }

    @Test("a failed load keeps the list and shows the error")
    func failure() async {
        struct Failure: Error, LocalizedError { var errorDescription: String? { "away" } }
        var state = BatteryListFeature.State()
        state.isLoading = true
        let store = TestStore(initialState: state) { BatteryListFeature() }
        await store.send(.devicesResponse(.failure(Failure()))) {
            $0.isLoading = false
            $0.error = "Failed to load devices: away"
        }
    }
}
