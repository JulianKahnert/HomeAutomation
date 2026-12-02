//
//  RoomHeatingTests.swift
//  HomeAutomationKitTests
//

import Foundation
@testable import HAImplementations
import HAModels
import Testing

@Suite("RoomHeating automation")
@HomeManagerActor
struct RoomHeatingTests {
    private let standardPlan = HeatingPlan([
        .init(weekdays: [.monday, .tuesday, .wednesday, .thursday, .friday],
              switchPoints: [SwitchPoint(hour: 6, targetInC: 21), SwitchPoint(hour: 22, targetInC: 17)]),
        .init(weekdays: [.saturday, .sunday],
              switchPoints: [SwitchPoint(hour: 8, targetInC: 22), SwitchPoint(hour: 23, targetInC: 17)])
    ])
    private let left = Radiator(query: .init(room: "Kitchen", device: "Left"))
    private let right = Radiator(query: .init(room: "Kitchen", device: "Right"))
    private let windowA = WindowContactSensor(query: .init(room: "Kitchen", device: "Window A"))
    private let windowB = WindowContactSensor(query: .init(room: "Kitchen", device: "Window B"))
    private let otherWindow = WindowContactSensor(query: .init(room: "Bath", device: "Window"))
    private let sleeper = ManualSleeper()
    private let homeManager = MockHomeAdapter()

    init() {
        homeManager.register(left, right, windowA, windowB, otherWindow)
    }

    private func room(plan: HeatingPlan? = nil) -> RoomHeating {
        RoomHeating("heating-kitchen", home: testHome, room: "Kitchen", radiators: [left, right], contacts: [.window(windowA), .window(windowB)], plan: plan, configuration: HeatingConfiguration(standardPlan: standardPlan))
    }

    /// 2026-11-18 is a Wednesday, 2026-11-21 a Saturday.
    private func date(day: Int, hour: Int, minute: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute)) ?? .distantPast
    }

    private func targets() -> [Double] {
        homeManager.performedActions.compactMap {
            if case .setTargetTemperature(_, let celsius) = $0.action { return celsius }
            return nil
        }
    }

    // MARK: - switch points

    @Test("Only the minute of a switch point triggers the room")
    func triggersAtSwitchPointsOnly() async throws {
        let room = room()

        #expect(try await room.shouldTrigger(with: .time(date: date(day: 18, hour: 6)), using: homeManager))
        #expect(try await !room.shouldTrigger(with: .time(date: date(day: 18, hour: 6, minute: 1)), using: homeManager))
        #expect(try await !room.shouldTrigger(with: .time(date: date(day: 18, hour: 8)), using: homeManager), "08:00 is a weekend switch point")
        #expect(try await room.shouldTrigger(with: .time(date: date(day: 21, hour: 8)), using: homeManager))
    }

    @Test("A switch point writes its target to every radiator with reason plan")
    func writesPlanTargetToAllRadiators() async throws {
        try await room().execute(using: homeManager, now: date(day: 18, hour: 6))

        let writes = homeManager.performedActions
        #expect(writes.map(\.action) == [
            .setHeating(left.heatingQuery.testKey, active: true), .setTargetTemperature(left.targetTemperatureQuery.testKey, celsius: 21),
            .setHeating(right.heatingQuery.testKey, active: true), .setTargetTemperature(right.targetTemperatureQuery.testKey, celsius: 21)
        ])
        #expect(writes.allSatisfy { $0.heating == .plan })
    }

    @Test("The weekend group writes the weekend target")
    func weekendTarget() async throws {
        try await room().execute(using: homeManager, now: date(day: 21, hour: 8))

        #expect(targets() == [22, 22])
    }

    @Test("A room with its own plan ignores the standard plan")
    func ownPlanWins() async throws {
        let own = HeatingPlan([.init(weekdays: [.wednesday], switchPoints: [SwitchPoint(hour: 6, targetInC: 19.5)])])

        try await room(plan: own).execute(using: homeManager, now: date(day: 18, hour: 6))

        #expect(targets() == [19.5, 19.5])
    }

    // MARK: - restart and manual changes

    @Test("A server start and the ticks between switch points write nothing, so a manual change survives")
    func manualChangeSurvivesRestartAndTicks() async throws {
        let room = room()
        homeManager.storageItems = [EntityStorageItem(key: left.targetTemperatureQuery.testKey, targetTemperatureInC: 25)]  // set by hand at the device

        #expect(try await !room.shouldTrigger(with: .serverStarted, using: homeManager))
        for minute in [1, 2, 30, 59] {
            #expect(try await !room.shouldTrigger(with: .time(date: date(day: 18, hour: 7, minute: minute)), using: homeManager))
        }
        #expect(try await !room.shouldTrigger(with: .change(entity: EntityStorageItem(key: left.targetTemperatureQuery.testKey, targetTemperatureInC: 25)), using: homeManager))
        #expect(homeManager.performedActions.isEmpty)

        // the next switch point overwrites it
        #expect(try await room.shouldTrigger(with: .time(date: date(day: 18, hour: 22)), using: homeManager))
        try await room.execute(using: homeManager, now: date(day: 18, hour: 22))
        #expect(targets() == [17, 17])
    }

    // MARK: - deploy

    @Test("A deploy writes the current plan target once with reason system, and keeps the plan target")
    func deployWritesCurrentPlanTarget() async throws {
        let room = room()

        #expect(try await room.shouldTrigger(with: .configDeployed, using: homeManager))
        try await room.execute(using: homeManager, now: date(day: 18, hour: 12, minute: 17), isDeploy: true)

        #expect(targets() == [21, 21])
        #expect(homeManager.performedActions.allSatisfy { $0.heating == .system })
    }

    @Test("After midnight a deploy writes the last target of the day before")
    func deployBeforeFirstSwitchPoint() async throws {
        try await room().execute(using: homeManager, now: date(day: 19, hour: 3), isDeploy: true)

        #expect(targets() == [17, 17])
    }

    @Test("A deploy writes the plan target with reason system to the radiators the fireplace does not switch off")
    func deployWritesPlanTargetToRadiatorsNotOff() async throws {
        let room = RoomHeating("heating-kitchen",
                               home: testHome,
                               room: "Kitchen",
                               radiators: [left, right],
                               contacts: [.window(windowA), .fireplace(testFireplaceRoom, radiators: [left])],
                               configuration: HeatingConfiguration(standardPlan: standardPlan))
        let now = date(day: 18, hour: 12, minute: 17)
        homeManager.storageItems = [
            EntityStorageItem(key: windowA.contactSensorQuery.testKey, timestamp: now.addingTimeInterval(-3600), isContactOpen: false)
        ]
        homeManager.fireplaceSwitches = [FireplaceSwitch(timestamp: now.addingTimeInterval(-600), isOn: true)]

        #expect(try await room.shouldTrigger(with: .configDeployed, using: homeManager))
        try await AutomationRunContext.$event.withValue(.configDeployed) {
            try await room.execute(using: homeManager, now: now, sleep: { _ in })
        }

        let writes = homeManager.performedActions
        #expect(writes.map(\.action) == [
            .setHeating(left.heatingQuery.testKey, active: false),
            .setHeating(right.heatingQuery.testKey, active: true), .setTargetTemperature(right.targetTemperatureQuery.testKey, celsius: 21)
        ])
        #expect(writes.map(\.heating) == [
            .fireplace,
            .system, .system
        ])
    }

    // MARK: - configuration

    @Test("The room survives the configuration JSON and names its radiators' entities")
    func codableAndEntityIds() throws {
        let room = room()

        let decoded = try JSONDecoder().decode(AnyAutomation.self, from: JSONEncoder().encode(AnyAutomation.create(from: room)))

        let decodedRoom = try #require(decoded.automation as? RoomHeating)
        #expect(decodedRoom.name == "heating-kitchen")
        #expect(decodedRoom.effectivePlan == standardPlan)
        #expect(Set(decodedRoom.getQueries()).isSuperset(of: [left.heatingQuery, left.targetTemperatureQuery, right.heatingQuery, right.targetTemperatureQuery]))
    }

    // MARK: - window-off

    private let noon = Date(timeIntervalSinceReferenceDate: 800_000_000)  // not at a switch point, whatever the zone is

    private func setWindow(_ window: WindowContactSensor, open: Bool, at date: Date) {
        homeManager.storageItems.append(EntityStorageItem(key: window.contactSensorQuery.testKey, timestamp: date, isContactOpen: open))
    }

    /// The server switched both radiators off for `reason` at `date`.
    private func seedOffWrites(reason: HeatingWriteReason = .window, at date: Date) {
        for radiator in [left, right] {
            homeManager.heatingWrites.append(seededWrite(timestamp: date, action: .setHeating(radiator.heatingQuery.testKey, active: false), reason: reason))
        }
    }

    /// The server returned both radiators to the plan target at `date`.
    private func seedPlanWrites(reason: HeatingWriteReason = .window, at date: Date, target: Double = 21) {
        for radiator in [left, right] {
            homeManager.heatingWrites.append(seededWrite(timestamp: date, action: .setTargetTemperature(radiator.targetTemperatureQuery.testKey, celsius: target), reason: reason))
        }
    }

    private func change(_ window: WindowContactSensor) -> HomeEvent {
        .change(entity: homeManager.storageItems.last { $0.key == window.contactSensorQuery.testKey }.unwrapped)
    }

    private func run(_ room: RoomHeating, now: Date) -> Task<Void, any Error> {
        let sleeper = sleeper
        return Task { @HomeManagerActor in try await room.execute(using: homeManager, now: now, sleep: { try await sleeper.sleep(for: $0) }) }
    }

    private func heatingWrites() -> [(HomeManagableAction, HeatingWriteReason?)] {
        homeManager.performedActions.map { ($0.action, $0.heating) }
    }

    @Test("An opening window triggers, waits the delay and then switches every radiator off with reason window")
    func windowOffAfterDelay() async throws {
        let room = room()
        setWindow(windowA, open: true, at: noon)
        #expect(try await room.shouldTrigger(with: change(windowA), using: homeManager))

        let task = run(room, now: noon)
        #expect(await sleeper.nextSleep() == .seconds(10))
        #expect(homeManager.performedActions.isEmpty)
        sleeper.wake()
        try await task.value

        #expect(homeManager.performedActions.map(\.action) == [.setHeating(left.heatingQuery.testKey, active: false), .setHeating(right.heatingQuery.testKey, active: false)])
        #expect(homeManager.performedActions.allSatisfy { $0.heating == .window })
    }

    @Test("A run that starts after part of the delay waits only the rest")
    func remainingDelay() async throws {
        setWindow(windowA, open: true, at: noon)

        let task = run(room(), now: noon.addingTimeInterval(4))

        #expect(await sleeper.nextSleep() == .seconds(6))
        sleeper.wake()
        try await task.value
        #expect(homeManager.actionCount("setHeating") == 2)
    }

    @Test("A window that closes within the delay writes nothing")
    func openAndCloseWithinDelay() async throws {
        let room = room()
        setWindow(windowA, open: true, at: noon)
        let task = run(room, now: noon)
        _ = await sleeper.nextSleep()

        setWindow(windowA, open: false, at: noon.addingTimeInterval(5))
        #expect(!(try await room.shouldTrigger(with: change(windowA), using: homeManager)), "it never went off, so there is nothing to end")
        sleeper.wake()   // the superseding run would cancel; the sleeping run looks again and sees it closed
        try await task.value

        #expect(homeManager.performedActions.isEmpty)
    }

    @Test("With several windows the room stays off until the last one closes, then returns to the plan at once")
    func severalWindows() async throws {
        let room = room()
        setWindow(windowA, open: true, at: noon)
        setWindow(windowB, open: true, at: noon.addingTimeInterval(3))
        setWindow(windowA, open: false, at: noon.addingTimeInterval(60))   // B is still open
        seedOffWrites(at: noon.addingTimeInterval(13))
        let afterA = noon.addingTimeInterval(60)

        #expect(try await room.shouldTrigger(with: change(windowA), using: homeManager))
        try await room.execute(using: homeManager, now: afterA, sleep: { _ in })
        #expect(homeManager.performedActions.map(\.action) == [.setHeating(left.heatingQuery.testKey, active: false), .setHeating(right.heatingQuery.testKey, active: false)])

        homeManager.performedActions.removeAll()
        let afterB = noon.addingTimeInterval(120)
        setWindow(windowB, open: false, at: afterB)
        #expect(try await room.shouldTrigger(with: change(windowB), using: homeManager))
        try await room.execute(using: homeManager, now: afterB, sleep: { _ in })

        #expect(targets() == [room.effectivePlan.planTarget(at: afterB).unwrapped, room.effectivePlan.planTarget(at: afterB).unwrapped])
        #expect(homeManager.performedActions.allSatisfy { $0.heating == .window })
    }

    /// One query that names no device fits both contacts of the room: every match counts, not the first.
    @Test("A contact query that fits two contacts counts both: open while either is, since the first one opened")
    func oneQueryFittingTwoContactsCountsBoth() async throws {
        let both = WindowContactSensor(query: .init(room: "Kitchen"))
        let contact = RoomContact.window(both)

        setWindow(windowA, open: false, at: noon)
        setWindow(windowB, open: false, at: noon.addingTimeInterval(10))
        let closed = try #require(await contact.currentState(with: homeManager))
        #expect(!closed.isOpen)
        #expect(closed.since == noon.addingTimeInterval(10), "closed since the last of them closed")

        setWindow(windowB, open: true, at: noon.addingTimeInterval(60))
        let oneOpen = try #require(await contact.currentState(with: homeManager))
        #expect(oneOpen.isOpen, "the second contact alone opens the room's window")
        #expect(oneOpen.since == noon.addingTimeInterval(60))

        setWindow(windowA, open: true, at: noon.addingTimeInterval(30))
        let bothOpen = try #require(await contact.currentState(with: homeManager))
        #expect(bothOpen.since == noon.addingTimeInterval(30), "counted since the first of the open ones opened")
    }

    @Test("Closing returns to the plan target, not to an old manual value")
    func closeReturnsToPlan() async throws {
        homeManager.storageItems = [EntityStorageItem(key: left.targetTemperatureQuery.testKey, targetTemperatureInC: 25)]  // manual value before
        setWindow(windowA, open: true, at: noon)
        setWindow(windowA, open: false, at: noon.addingTimeInterval(600))
        seedOffWrites(at: noon.addingTimeInterval(10))
        let now = noon.addingTimeInterval(600)

        try await room().execute(using: homeManager, now: now, sleep: { _ in })

        let target = standardPlan.planTarget(at: now).unwrapped
        #expect(targets() == [target, target])
        #expect(!targets().contains(25))
    }

    @Test("A switch point while a window is open leaves the radiators off")
    func switchPointKeepsOff() async throws {
        let switchPoint = date(day: 18, hour: 22)
        setWindow(windowA, open: true, at: switchPoint.addingTimeInterval(-3600))

        try await room().execute(using: homeManager, now: switchPoint, sleep: { _ in })

        #expect(targets().isEmpty)
        #expect(homeManager.performedActions.map(\.action) == [.setHeating(left.heatingQuery.testKey, active: false), .setHeating(right.heatingQuery.testKey, active: false)])
    }

    @Test("A switch point while the room is off reports the new plan target without sending it")
    func switchPointWhileOffRecordsPlan() async throws {
        let switchPoint = date(day: 18, hour: 22)
        setWindow(windowA, open: true, at: switchPoint.addingTimeInterval(-3600))

        try await room().execute(using: homeManager, now: switchPoint, sleep: { _ in })

        let planTargets = homeManager.storageItems.filter { $0.key == testPlanTargetKey(room: "Kitchen") }
        #expect(planTargets.map(\.targetTemperatureInC) == [17])
        #expect(planTargets.first?.origin == .server)
        // nothing but the off writes went to the adapter, and the last write that reached a radiator is still the off write
        #expect(homeManager.performedActions.map(\.action) == [.setHeating(left.heatingQuery.testKey, active: false), .setHeating(right.heatingQuery.testKey, active: false)])
        #expect(await homeManager.lastHeatingWrite(of: left.heatingQuery.testKey.function.unwrapped)?.isActive == false)
    }

    @Test("A switch point while a window waits out its delay sends the plan target when the window closes in time")
    func switchPointWithWindowClosingWithinDelay() async throws {
        let switchPoint = date(day: 18, hour: 22)
        setWindow(windowA, open: true, at: switchPoint.addingTimeInterval(-5))

        let task = run(room(), now: switchPoint)
        #expect(await sleeper.nextSleep() == .seconds(5))
        setWindow(windowA, open: false, at: switchPoint.addingTimeInterval(3))
        sleeper.wake()
        try await task.value

        #expect(targets() == [17, 17])
        #expect(homeManager.heatingWrites.allSatisfy { $0.isActive != false }, "the radiators never went off")
    }

    @Test("A time event processed after its minute still writes its switch point")
    func lateTimeEvent() async throws {
        try await AutomationRunContext.$event.withValue(.time(date: date(day: 18, hour: 6))) {
            try await room().execute(using: homeManager)
        }

        #expect(targets() == [21, 21])
    }

    @Test("A window change while the room is off sends nothing and reports the unchanged plan target once")
    func onlySwitchPointsRecordPlan() async throws {
        setWindow(windowA, open: true, at: noon.addingTimeInterval(-3600))

        try await room().execute(using: homeManager, now: noon, sleep: { _ in })

        #expect(targets().isEmpty)
        let planTargets = homeManager.storageItems.filter { $0.key == testPlanTargetKey(room: "Kitchen") }
        #expect(planTargets.count == 1)
    }

    @Test("Another room's window does not trigger the room")
    func otherRoomUnaffected() async throws {
        setWindow(otherWindow, open: true, at: noon)

        #expect(try await !room().shouldTrigger(with: .change(entity: EntityStorageItem(key: otherWindow.contactSensorQuery.testKey, timestamp: noon, isContactOpen: true)), using: homeManager))
    }

    @Test("A restart with an open window switches the room off by itself; a restart with closed windows writes nothing")
    func restart() async throws {
        let room = room()
        setWindow(windowA, open: true, at: noon.addingTimeInterval(-3600))   // opened long before the restart
        setWindow(windowB, open: false, at: noon.addingTimeInterval(-7200))

        // no contact re-sent by the adapter: the room reads its own contacts
        #expect(try await room.shouldTrigger(with: .serverStarted, using: homeManager))
        try await room.execute(using: homeManager, now: noon, sleep: { _ in Issue.record("must not wait"); })

        #expect(homeManager.performedActions.map(\.action) == [.setHeating(left.heatingQuery.testKey, active: false), .setHeating(right.heatingQuery.testKey, active: false)])
        #expect(homeManager.performedActions.allSatisfy { $0.heating == .window })
        #expect(targets().isEmpty)
    }

    @Test("A restart with every window closed triggers nothing, so a manual value stays")
    func restartAllClosed() async throws {
        setWindow(windowA, open: false, at: noon.addingTimeInterval(-3600))
        setWindow(windowB, open: false, at: noon.addingTimeInterval(-7200))

        #expect(try await !room().shouldTrigger(with: .serverStarted, using: homeManager))
        #expect(try await !room().shouldTrigger(with: change(windowA), using: homeManager), "the adapter's re-sent closed contact")
        #expect(homeManager.performedActions.isEmpty)
    }

    @Test("A re-sent closed contact after a restart writes nothing, although an older open row is stored")
    func resentClosedAfterRestart() async throws {
        let room = room()
        setWindow(windowA, open: true, at: noon.addingTimeInterval(-7200))
        setWindow(windowA, open: false, at: noon.addingTimeInterval(-7000))
        seedOffWrites(at: noon.addingTimeInterval(-7190))
        seedPlanWrites(at: noon.addingTimeInterval(-7000))   // the room went back to the plan then
        homeManager.heatingWrites += [seededWrite(timestamp: noon.addingTimeInterval(-600), action: .setTargetTemperature(left.targetTemperatureQuery.testKey, celsius: 25), reason: .system)]
        // the adapter's resync after the restart: the state did not change, so it is not stored, but it is an event
        let resync = HomeEvent.change(entity: EntityStorageItem(key: windowA.contactSensorQuery.testKey, timestamp: noon, isContactOpen: false))

        #expect(try await !room.shouldTrigger(with: resync, using: homeManager))
        #expect(homeManager.performedActions.isEmpty)
    }

    @Test("A re-sent closed contact after the cache expired writes nothing in a room that never went off")
    func resentClosedAfterCacheExpiry() async throws {
        let room = room()
        setWindow(windowA, open: true, at: noon.addingTimeInterval(-3600))   // open for a while, then closed again
        setWindow(windowA, open: false, at: noon.addingTimeInterval(-3590))  // within the delay: the room never went off
        let resync = HomeEvent.change(entity: EntityStorageItem(key: windowA.contactSensorQuery.testKey, timestamp: noon, isContactOpen: false))   // the resync two hours later

        #expect(try await !room.shouldTrigger(with: resync, using: homeManager))
        #expect(homeManager.performedActions.isEmpty)
    }

    @Test("Closing the window of a room the server switched off for it triggers the return to the plan")
    func closingEndsWhatTheServerDid() async throws {
        let room = room()
        setWindow(windowA, open: true, at: noon)
        seedOffWrites(at: noon.addingTimeInterval(10))
        setWindow(windowA, open: false, at: noon.addingTimeInterval(600))

        #expect(try await room.shouldTrigger(with: change(windowA), using: homeManager))
    }

    @Test("The overview names the room by its display name and short label, and falls back to the place")
    func displayNames() async {
        let directory = testDirectory(room())
        let roomID = TestIDs.shared.roomID(home: testHome, room: "Kitchen")
        let plain = await room().heatingSources(roomID: roomID, directory: directory)
        #expect(plain.name == "Kitchen")
        #expect(plain.shortName == nil)

        let named = await RoomHeating("heating-kitchen",
                                      home: testHome,
                                      room: "Kitchen",
                                      radiators: [left],
                                      displayName: "Küche unten",
                                       shortLabel: "Küche",
                                configuration: HeatingConfiguration(standardPlan: standardPlan)).heatingSources(roomID: roomID, directory: directory)
        #expect(named.roomID == roomID)
        #expect(named.name == "Küche unten")
        #expect(named.shortName == "Küche")
    }

    @Test("A room configured before the display names existed still decodes")
    func displayNamesAreOptionalInJSON() throws {
        let encoded = try JSONEncoder().encode(AnyAutomation.create(from: room()))
        let decodedRoom = try #require(JSONDecoder().decode(AnyAutomation.self, from: encoded).automation as? RoomHeating)
        #expect(decodedRoom.displayName == nil)
        #expect(decodedRoom.shortLabel == nil)
    }

    @Test("Window contacts survive the configuration JSON and name their entities")
    func contactsCodable() throws {
        let decoded = try JSONDecoder().decode(AnyAutomation.self, from: JSONEncoder().encode(AnyAutomation.create(from: room())))

        let decodedRoom = try #require(decoded.automation as? RoomHeating)
        #expect(Set(decodedRoom.getQueries()).isSuperset(of: [windowA.contactSensorQuery, windowB.contactSensorQuery]))
    }
}
