//
//  HeatingFireplaceFeatureTests.swift
//  ControllerTests
//

import ComposableArchitecture
@testable import Controller
import Foundation
import HAModels
import ServerClient
import Testing
import UserNotifications

private final class Calls: @unchecked Sendable {
    struct Call: Equatable {
        let room: RoomID
        let isOn: Bool
    }

    private let lock = NSLock()
    private var entries: [Call] = []

    func append(_ room: RoomID, _ isOn: Bool) { lock.withLock { entries.append(Call(room: room, isOn: isOn)) } }
    var all: [Call] { lock.withLock { entries } }
}

@MainActor
@Suite("Fireplace in the Heizung tab")
struct HeatingFireplaceFeatureTests {
    private struct Failure: Error, Equatable {}

    private let start = Date(timeIntervalSince1970: 1_000_000)
    private let living = HeatingPreviewData.roomID(named: "Wohnzimmer")
    private let cabin = HeatingPreviewData.roomID(named: "Hütte")

    private func info(_ room: RoomID, _ name: String, _ state: FireplaceState) -> FireplaceInfo {
        FireplaceInfo(roomID: room, roomName: name, homeName: "Zuhause", state: state)
    }

    private func livingInfo(_ state: FireplaceState) -> FireplaceInfo { info(living, "Wohnzimmer", state) }

    private func store(initial: [FireplaceInfo],
                       loaded: [FireplaceInfo]? = nil,
                       switching: @escaping @Sendable (RoomID, Bool) async throws -> FireplaceState,
                       calls: Calls = Calls()) -> TestStoreOf<HeatingFeature> {
        var state = HeatingFeature.State()
        state.fireplaces = initial
        let now = start
        let loaded = loaded ?? initial
        return TestStore(initialState: state) {
            HeatingFeature()
        } withDependencies: {
            $0.date = .constant(now)
            $0.serverClient.getDevices = { [] }
            $0.serverClient.getHeatingOverview = { HeatingOverview(rooms: []) }
            $0.serverClient.getFireplaces = { loaded }
            $0.serverClient.setFireplace = { room, isOn in
                calls.append(room, isOn)
                return try await switching(room, isOn)
            }
        }
    }

    @Test("loading the tab reads the fireplaces from the server")
    func loadsState() async {
        let burning = FireplaceState(isOn: true, since: start.addingTimeInterval(-3_600))
        let store = store(initial: [], loaded: [livingInfo(burning)], switching: { _, _ in .off })
        store.exhaustivity = .off

        await store.send(.task)
        await store.receive(\.fireplacesLoaded.success)

        #expect(store.state.fireplaces == [livingInfo(burning)])
        #expect(store.state.fireplace == burning)
    }

    @Test("switching on shows the state at once and keeps the server's answer")
    func switchOn() async {
        let answer = FireplaceState(isOn: true, since: start.addingTimeInterval(2))
        let calls = Calls()
        let store = store(initial: [livingInfo(.off)], switching: { _, _ in answer }, calls: calls)

        await store.send(.setFireplace(living, true)) {
            $0.fireplaces = [self.livingInfo(FireplaceState(isOn: true, since: self.start))]
        }
        await store.receive(\.fireplaceSwitched) {
            $0.fireplaces = [self.livingInfo(answer)]
        }

        #expect(calls.all == [.init(room: living, isOn: true)])
    }

    @Test("switching off asks the server and shows off")
    func switchOff() async {
        let calls = Calls()
        let store = store(initial: [livingInfo(FireplaceState(isOn: true, since: start))], switching: { _, _ in .off }, calls: calls)

        await store.send(.setFireplace(living, false)) { $0.fireplaces = [self.livingInfo(.off)] }
        await store.receive(\.fireplaceSwitched)

        #expect(calls.all == [.init(room: living, isOn: false)])
    }

    @Test("asking for the state the tab shows still asks the server, which may know better")
    func staleTab() async {
        let calls = Calls()
        let answer = FireplaceState(isOn: true, since: start.addingTimeInterval(-60))
        let store = store(initial: [livingInfo(FireplaceState(isOn: true, since: start))], switching: { _, _ in answer }, calls: calls)

        await store.send(.setFireplace(living, true))
        await store.receive(\.fireplaceSwitched) { $0.fireplaces = [self.livingInfo(answer)] }

        #expect(calls.all == [.init(room: living, isOn: true)])
    }

    @Test("a failed switch shows the error and goes back to what the switch says")
    func failure() async {
        let truth = [livingInfo(.off)]
        let store = store(initial: truth, loaded: truth, switching: { _, _ in throw Failure() })

        await store.send(.setFireplace(living, true)) {
            $0.fireplaces = [self.livingInfo(FireplaceState(isOn: true, since: self.start))]
        }
        await store.receive(\.fireplaceSwitched) {
            $0.fireplaceError = Failure().localizedDescription
        }
        await store.receive(\.fireplacesLoaded.success) { $0.fireplaces = truth }
        await store.send(.dismissFireplaceError) { $0.fireplaceError = nil }
    }

    @Test("a busy server keeps the shown state and reloads after a short delay")
    func busy() async {
        let clock = TestClock()
        let applied = [livingInfo(FireplaceState(isOn: true, since: start.addingTimeInterval(3)))]
        let store = store(initial: [livingInfo(.off)], loaded: applied, switching: { _, _ in throw ServerClientError.busy })
        store.dependencies.continuousClock = clock

        await store.send(.setFireplace(living, true)) {
            $0.fireplaces = [self.livingInfo(FireplaceState(isOn: true, since: self.start))]
        }
        await store.receive(\.fireplaceSwitched)
        await clock.advance(by: .seconds(5))
        await store.receive(\.fireplacesLoaded.success) {
            $0.fireplaces = applied
        }
    }

    // MARK: Two fireplaces

    @Test("two fireplaces keep their own state; switching one on leaves the other alone")
    func twoFireplacesKeepTheirOwnState() async {
        let cabinBurning = FireplaceState(isOn: true, since: start.addingTimeInterval(-600))
        let answer = FireplaceState(isOn: true, since: start.addingTimeInterval(2))
        let calls = Calls()
        let store = store(initial: [livingInfo(.off), info(cabin, "Hütte", cabinBurning)], switching: { _, _ in answer }, calls: calls)

        await store.send(.setFireplace(living, true)) {
            $0.fireplaces = [self.livingInfo(FireplaceState(isOn: true, since: self.start)), self.info(self.cabin, "Hütte", cabinBurning)]
        }
        await store.receive(\.fireplaceSwitched) {
            $0.fireplaces = [self.livingInfo(answer), self.info(self.cabin, "Hütte", cabinBurning)]
        }

        #expect(calls.all == [.init(room: living, isOn: true)])
    }

    @Test("switching one of two burning fireplaces off leaves the other burning, and the title keeps the one that burns")
    func switchingOneOffLeavesTheOther() async {
        let livingBurning = FireplaceState(isOn: true, since: start.addingTimeInterval(-3_600))
        let cabinBurning = FireplaceState(isOn: true, since: start.addingTimeInterval(-600))
        let store = store(initial: [livingInfo(livingBurning), info(cabin, "Hütte", cabinBurning)], switching: { _, _ in .off })

        #expect(store.state.fireplace == livingBurning)
        await store.send(.setFireplace(living, false)) {
            $0.fireplaces = [self.livingInfo(.off), self.info(self.cabin, "Hütte", cabinBurning)]
        }
        await store.receive(\.fireplaceSwitched)

        #expect(store.state.fireplaces.map(\.state.isOn) == [false, true])
        #expect(store.state.fireplace == cabinBurning)
    }

    @Test("with no fireplace burning the title shows off")
    func titleIsOffWithoutAFire() {
        var state = HeatingFeature.State()
        state.fireplaces = [livingInfo(.off), info(cabin, "Hütte", .off)]

        #expect(state.fireplace == .off)
    }

    @Test("the push action looks the fireplace up by the names of home and room and switches that one on")
    func pushSwitchesOnTheNamedFireplace() async {
        let calls = Calls()
        let answer = FireplaceState(isOn: true, since: start.addingTimeInterval(2))
        let store = store(initial: [livingInfo(.off), info(cabin, "Hütte", .off)], switching: { _, _ in answer }, calls: calls)
        store.exhaustivity = .off

        await store.send(.switchFireplaceOn(home: "Zuhause", room: "Hütte"))
        await store.receive(\.setFireplace)
        await store.receive(\.fireplaceSwitched)

        #expect(calls.all == [.init(room: cabin, isOn: true)])
        #expect(store.state.fireplaces.map(\.state.isOn) == [false, true])
    }

    @Test("a push for a fireplace the server does not list switches nothing")
    func pushForAnUnknownFireplace() async {
        let calls = Calls()
        let store = store(initial: [livingInfo(.off)], switching: { _, _ in .off }, calls: calls)
        store.exhaustivity = .off

        await store.send(.switchFireplaceOn(home: "Zuhause", room: "Keller"))
        await store.finish()

        #expect(calls.all.isEmpty)
    }

    // MARK: Toolbar and push

    @Test("the notification id of a reminder names home and room, and the app reads them back")
    func notificationIdParsing() {
        let room = FireplaceRoom(home: HomeName("Zuhause"), room: RoomName("Wohnzimmer"))
        let id = Fireplace.reminderNotificationId(for: room)

        let parsed = FireplaceNotification.fireplace(inNotificationId: id)
        #expect(parsed?.home == "Zuhause")
        #expect(parsed?.room == "Wohnzimmer")
    }

    @Test("every fireplace has its own reminder id")
    func notificationIdsDiffer() {
        let one = FireplaceNotification.fireplace(inNotificationId: Fireplace.reminderNotificationId(for: FireplaceRoom(home: HomeName("Zuhause"), room: RoomName("Wohnzimmer"))))
        let two = FireplaceNotification.fireplace(inNotificationId: Fireplace.reminderNotificationId(for: FireplaceRoom(home: HomeName("Zuhause"), room: RoomName("Hütte"))))

        #expect(one?.room == "Wohnzimmer")
        #expect(two?.room == "Hütte")
    }

    @Test("an id that is no reminder, or names no room, parses to nothing")
    func notificationIdRejectsOthers() {
        let room = FireplaceRoom(home: HomeName("Zuhause"), room: RoomName("Wohnzimmer"))

        #expect(FireplaceNotification.fireplace(inNotificationId: Fireplace.notificationId(for: room)) == nil)
        #expect(FireplaceNotification.fireplace(inNotificationId: "window-open") == nil)
        #expect(FireplaceNotification.fireplace(inNotificationId: Fireplace.reminderNotificationPrefix) == nil)
        #expect(FireplaceNotification.fireplace(inNotificationId: Fireplace.reminderNotificationPrefix + "Zuhause") == nil)
    }

    @Test("a name with a space or a dash survives the id")
    func notificationIdKeepsOddNames() {
        let room = FireplaceRoom(home: HomeName("Zuhause"), room: RoomName("Bad - OG"))
        let parsed = FireplaceNotification.fireplace(inNotificationId: Fireplace.reminderNotificationId(for: room))

        #expect(parsed?.home == "Zuhause")
        #expect(parsed?.room == "Bad - OG")
    }

    @Test("the subtitle says when the server asks whether the fireplace still burns, and is empty while it is off")
    func hint() {
        let burning = FireplaceState(isOn: true, since: start)
        let asksAt = start.addingTimeInterval(Fireplace.maxDuration)

        #expect(HeatingFormat.fireplaceHint(burning, now: asksAt.addingTimeInterval(-3_600)) == "Fireplace on · asks in 1 h")
        #expect(HeatingFormat.fireplaceHint(burning, now: asksAt.addingTimeInterval(-1_800)) == "Fireplace on · asks in < 1 h")
        #expect(HeatingFormat.fireplaceHint(burning, now: asksAt.addingTimeInterval(60)) == "Fireplace on · asks soon")
        #expect(HeatingFormat.fireplaceHint(.off, now: start) == nil)
    }

    @Test("while the question is open the subtitle says so")
    func hintWhileAsking() {
        let asking = FireplaceState(isOn: true, since: start, asksAt: start.addingTimeInterval(Fireplace.maxDuration), isAsking: true)

        #expect(HeatingFormat.fireplaceHint(asking, now: start.addingTimeInterval(Fireplace.maxDuration + 60)) == "Fireplace on · question open")
    }

    @Test("the push category carries the action that switches the fireplace on, without opening the app")
    func notificationCategory() {
        let category = FireplaceNotification.category

        #expect(category.identifier == Fireplace.notificationCategory)
        #expect(category.actions.map(\.identifier) == [Fireplace.switchOnActionId])
        #expect(category.actions.first?.options.contains(.foreground) == false)
    }

    @Test("only the fireplace action asks for a switch")
    func notificationAction() {
        #expect(FireplaceNotification.requestedState(forAction: Fireplace.switchOnActionId) == true)
        #expect(FireplaceNotification.requestedState(forAction: UNNotificationDefaultActionIdentifier) == nil)
        #expect(FireplaceNotification.requestedState(forAction: UNNotificationDismissActionIdentifier) == nil)
    }
}
