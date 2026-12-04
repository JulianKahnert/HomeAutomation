//
//  HeatingFeatureTests.swift
//  ControllerTests
//

import ComposableArchitecture
@testable import Controller
import Foundation
import HAModels
import Testing

private final class RequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []

    func append(_ entry: String) { lock.withLock { entries.append(entry) } }
    var all: [String] { lock.withLock { entries } }
}

@MainActor
@Suite("HeatingFeature")
struct HeatingFeatureTests {
    private struct Failure: Error, Equatable {}

    /// The id of a room by its name: the same name is the same room, the selection holds it as text.
    nonisolated private static func id(_ name: String) -> RoomID { HeatingPreviewData.roomID(named: name) }

    nonisolated private static func room(_ name: String, ist: Double?, plan: Double? = 21) -> HeatingOverviewRoom {
        HeatingOverviewRoom(roomID: HeatingPreviewData.roomID(named: name), name: name, shortName: name, ist: ist, sollPlan: plan, istSource: .thermostats(["Thermo"]))
    }

    nonisolated private static func detail(_ roomID: RoomID, name: String, _ range: HeatingRange) -> HeatingRoomDetail {
        HeatingRoomDetail(roomID: roomID,
                          name: name,
                          range: range,
                          istSource: .thermostats(["Thermo"]),
                          radiators: ["Thermo"],
                          samples: [HeatingSample(date: Date(timeIntervalSince1970: 1_000), ist: 20, sollPlan: 21, valves: [10])])
    }

    private func store(rooms: [HeatingOverviewRoom], requests: RequestLog = RequestLog()) -> TestStoreOf<HeatingFeature> {
        let store = TestStore(initialState: HeatingFeature.State()) {
            HeatingFeature()
        } withDependencies: {
            $0.date = .constant(Date(timeIntervalSince1970: 1_800_000_000))
            $0.serverClient.getFireplaces = { [] }
            $0.serverClient.getDevices = { [] }
            $0.serverClient.getHeatingOverview = { HeatingOverview(rooms: rooms) }
            $0.serverClient.getHeatingRoom = { roomID, range in
                let name = rooms.first { $0.roomID == roomID }?.name ?? roomID.description
                requests.append("\(name) \(range.rawValue)")
                return Self.detail(roomID, name: name, range)
            }
        }
        store.exhaustivity = .off
        return store
    }

    private func loaded(_ rooms: [HeatingOverviewRoom], requests: RequestLog = RequestLog()) async -> TestStoreOf<HeatingFeature> {
        let store = store(rooms: rooms, requests: requests)
        await store.send(.task)
        await store.receive(\.overviewResponse.success)
        return store
    }

    // MARK: Overview

    @Test("rooms are sorted coldest first and rooms without an actual value come last")
    func sorting() async {
        let store = await loaded([Self.room("Warm", ist: 22), Self.room("Leer", ist: nil), Self.room("Kalt", ist: 18), Self.room("Ok", ist: 21)])
        #expect(store.state.rooms.map(\.name) == ["Kalt", "Ok", "Warm", "Leer"])
    }

    @Test("loading selects nothing and asks for no detail")
    func noSelectionAfterLoad() async {
        let requests = RequestLog()
        let store = await loaded([Self.room("Bad", ist: 20)], requests: requests)
        #expect(store.state.selectedRoomID == nil)
        #expect(store.state.detail == nil)
        #expect(requests.all.isEmpty)
    }

    @Test("the overview remembers when it was loaded")
    func updatedAt() async {
        let moment = Date(timeIntervalSince1970: 1_800_000_000)
        let store = TestStore(initialState: HeatingFeature.State()) {
            HeatingFeature()
        } withDependencies: {
            $0.date = .constant(moment)
            $0.serverClient.getFireplaces = { [] }
            $0.serverClient.getDevices = { [] }
            $0.serverClient.getHeatingOverview = { HeatingOverview(rooms: [Self.room("Bad", ist: 20)]) }
        }
        store.exhaustivity = .off
        await store.send(.task)
        await store.receive(\.overviewResponse.success)
        #expect(store.state.updatedAt == moment)
    }

    // MARK: Detail

    @Test("selecting a room loads its detail for the selected range")
    func selectRoom() async {
        let requests = RequestLog()
        let store = await loaded([Self.room("Bad", ist: 20), Self.room("Küche", ist: 21)], requests: requests)
        await store.send(.selectRoom(Self.id("Küche")))
        await store.receive(\.detailResponse.success)
        #expect(store.state.selectedRoomID == Self.id("Küche"))
        #expect(store.state.detail?.roomID == HeatingPreviewData.roomID(named: "Küche"))
        #expect(requests.all == ["Küche 24h"])
    }

    @Test("changing the range reloads the selected room for that range")
    func rangeChangeReloads() async {
        let requests = RequestLog()
        let store = await loaded([Self.room("Bad", ist: 20)], requests: requests)
        await store.send(.selectRoom(Self.id("Bad")))
        await store.receive(\.detailResponse.success)
        await store.send(.binding(.set(\.range, .week)))
        await store.receive(\.detailResponse.success)
        #expect(requests.all == ["Bad 24h", "Bad 7d"])
        #expect(store.state.detail?.range == .week)
    }

    @Test("closing the detail clears the selection")
    func closeDetail() async {
        let store = await loaded([Self.room("Bad", ist: 20)])
        await store.send(.selectRoom(Self.id("Bad")))
        await store.receive(\.detailResponse.success)
        await store.send(.selectRoom(nil))
        #expect(store.state.selectedRoomID == nil)
        #expect(store.state.detail == nil)
    }

    @Test("a refresh keeps the selected room and range")
    func refreshKeepsSelection() async {
        let requests = RequestLog()
        let store = await loaded([Self.room("Bad", ist: 20), Self.room("Küche", ist: 21)], requests: requests)
        await store.send(.selectRoom(Self.id("Küche")))
        await store.receive(\.detailResponse.success)
        await store.send(.binding(.set(\.range, .twoHours)))
        await store.receive(\.detailResponse.success)
        await store.send(.refresh)
        await store.receive(\.overviewResponse.success)
        await store.receive(\.detailResponse.success)
        #expect(requests.all.last == "Küche 2h")
        #expect(store.state.selectedRoomID == Self.id("Küche"))
    }

    @Test("a refresh without the selected room clears the selection")
    func refreshDropsVanishedRoom() async {
        let rooms = LockedRooms([Self.room("Bad", ist: 20)])
        let store = TestStore(initialState: HeatingFeature.State()) {
            HeatingFeature()
        } withDependencies: {
            $0.date = .constant(Date(timeIntervalSince1970: 1_800_000_000))
            $0.serverClient.getFireplaces = { [] }
            $0.serverClient.getDevices = { [] }
            $0.serverClient.getHeatingOverview = { HeatingOverview(rooms: rooms.value) }
            $0.serverClient.getHeatingRoom = { roomID, range in Self.detail(roomID, name: roomID.description, range) }
        }
        store.exhaustivity = .off
        await store.send(.task)
        await store.receive(\.overviewResponse.success)
        await store.send(.selectRoom(Self.id("Bad")))
        await store.receive(\.detailResponse.success)
        rooms.value = [Self.room("Küche", ist: 20)]
        await store.send(.refresh)
        await store.receive(\.overviewResponse.success)
        #expect(store.state.selectedRoomID == nil)
        #expect(store.state.detail == nil)
    }

    // MARK: Empty and error states

    @Test("without heating rooms there is an empty overview and nothing is requested")
    func noRooms() async {
        let requests = RequestLog()
        let store = await loaded([], requests: requests)
        #expect(store.state.rooms.isEmpty)
        #expect(store.state.error == nil)
        #expect(requests.all.isEmpty)
    }

    @Test("the empty state points to the configuration")
    func noRoomsHint() {
        #expect(HeatingFeature.noRoomsHint.contains("RoomHeating"))
        #expect(HeatingFeature.noRoomsHint.contains("configuration"))
    }

    @Test("an unreachable server is an error state without rooms")
    func serverNotReachable() async {
        let store = TestStore(initialState: HeatingFeature.State()) {
            HeatingFeature()
        } withDependencies: {
            $0.date = .constant(Date(timeIntervalSince1970: 1_800_000_000))
            $0.serverClient.getFireplaces = { [] }
            $0.serverClient.getDevices = { [] }
            $0.serverClient.getHeatingOverview = { throw Failure() }
        }
        store.exhaustivity = .off
        await store.send(.task)
        await store.receive(\.overviewResponse.failure)
        #expect(store.state.error != nil)
        #expect(store.state.rooms.isEmpty)
    }

    @Test("a failed reload keeps the rooms it showed and only sets the error")
    func failedReloadKeepsRooms() async {
        let calls = LockIsolated(0)
        let store = TestStore(initialState: HeatingFeature.State()) {
            HeatingFeature()
        } withDependencies: {
            $0.date = .constant(Date(timeIntervalSince1970: 1_800_000_000))
            $0.serverClient.getFireplaces = { [] }
            $0.serverClient.getDevices = { [] }
            $0.serverClient.getHeatingOverview = {
                calls.withValue { $0 += 1 }
                guard calls.value == 1 else { throw Failure() }
                return HeatingOverview(rooms: [Self.room("Bad", ist: 20)])
            }
        }
        store.exhaustivity = .off
        await store.send(.task)
        await store.receive(\.overviewResponse.success)
        await store.send(.refresh)
        await store.receive(\.overviewResponse.failure)
        #expect(store.state.rooms.map(\.name) == ["Bad"])
        #expect(store.state.error != nil)
    }

    @Test("a failing detail keeps the rooms and sets a detail error")
    func detailFailure() async {
        let store = TestStore(initialState: HeatingFeature.State()) {
            HeatingFeature()
        } withDependencies: {
            $0.date = .constant(Date(timeIntervalSince1970: 1_800_000_000))
            $0.serverClient.getFireplaces = { [] }
            $0.serverClient.getDevices = { [] }
            $0.serverClient.getHeatingOverview = { HeatingOverview(rooms: [Self.room("Bad", ist: 20)]) }
            $0.serverClient.getHeatingRoom = { _, _ in throw Failure() }
        }
        store.exhaustivity = .off
        await store.send(.task)
        await store.receive(\.overviewResponse.success)
        await store.send(.selectRoom(Self.id("Bad")))
        await store.receive(\.detailResponse.failure)
        #expect(store.state.rooms.count == 1)
        #expect(store.state.detailError != nil)
        #expect(store.state.detail == nil)
    }

    private static func device(_ name: String, room: String?) -> DeviceListItem {
        DeviceListItem(id: UUID(), name: name, category: "Sensor", homeId: UUID(), homeName: "Zuhause", roomId: nil, roomName: room, hasBattery: false, batteryLevel: nil, isReachable: true, lastSeen: nil)
    }

    @Test("tapping a device name resolves it by name and room and pushes the device detail")
    func openDevice() async {
        let other = Self.device("Thermo", room: "Küche")
        let bad = Self.device("Thermo", room: "Bad")
        let store = TestStore(initialState: HeatingFeature.State()) {
            HeatingFeature()
        } withDependencies: {
            $0.date = .constant(Date(timeIntervalSince1970: 1_800_000_000))
            $0.serverClient.getFireplaces = { [] }
            $0.serverClient.getDevices = { [other, bad] }
            $0.serverClient.getHeatingOverview = { HeatingOverview(rooms: [Self.room("Bad", ist: 20)]) }
            $0.serverClient.getHeatingRoom = { roomID, range in Self.detail(roomID, name: "Bad", range) }
        }
        store.exhaustivity = .off
        await store.send(.task)
        await store.receive(\.devicesLoaded.success)
        await store.receive(\.overviewResponse.success)
        await store.send(.selectRoom(Self.id("Bad")))
        await store.receive(\.detailResponse.success)
        await store.send(.openDevice(name: "Unknown"))
        #expect(store.state.path.isEmpty)
        await store.send(.openDevice(name: "Thermo"))
        #expect(store.state.path.count == 1)
        guard case let .device(detail)? = store.state.path.last else { Issue.record("no device pushed"); return }
        #expect(detail.deviceId == bad.id)
    }

    @Test("a name that only other rooms share is ambiguous: not openable, nothing pushed")
    func ambiguousDevice() async {
        let devices = [Self.device("Thermo", room: "Küche"), Self.device("Thermo", room: "Flur"), Self.device("Solo", room: "Küche")]
        #expect(HeatingFeature.device(named: "Thermo", room: "Bad", in: devices) == nil)
        #expect(HeatingFeature.device(named: "Solo", room: "Bad", in: devices) == devices[2])
        #expect(HeatingFeature.openableNames(room: "Bad", in: devices) == ["Solo"])
        var state = HeatingFeature.State()
        state.devices = devices
        state.detail = Self.detail(Self.id("Bad"), name: "Bad", .day)
        let store = TestStore(initialState: state) { HeatingFeature() }
        await store.send(.openDevice(name: "Thermo"))
    }
}

private final class LockedRooms: @unchecked Sendable {
    private let lock = NSLock()
    private var rooms: [HeatingOverviewRoom]
    init(_ rooms: [HeatingOverviewRoom]) { self.rooms = rooms }
    var value: [HeatingOverviewRoom] {
        get { lock.withLock { rooms } }
        set { lock.withLock { rooms = newValue } }
    }
}
