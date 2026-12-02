//
//  RoomHeatingFireplaceTests.swift
//  HomeAutomationKitTests
//

import Foundation
@testable import HAImplementations
import HAModels
import Testing

@Suite("RoomHeating follows the fireplace")
@HomeManagerActor
struct RoomHeatingFireplaceTests {
    private let plan = HeatingPlan([
        .init(weekdays: [.monday, .tuesday, .wednesday, .thursday, .friday, .saturday, .sunday],
              switchPoints: [SwitchPoint(hour: 6, targetInC: 21), SwitchPoint(hour: 22, targetInC: 17)])
    ])
    private let left = Radiator(query: .init(room: "Cellar", device: "Left"))
    private let window = WindowContactSensor(query: .init(room: "Cellar", device: "Window"))
    private let homeManager = MockHomeAdapter()

    init() {
        homeManager.register(left, window)
    }

    private let noon = Date(timeIntervalSinceReferenceDate: 800_000_000)   // not at a switch point, whatever the zone is

    private func room() -> RoomHeating {
        RoomHeating("heating-cellar",
                    home: testHome,
                    room: "Cellar",
                    radiators: [left],
                    contacts: [.window(window), .fireplace(testFireplaceRoom)],
                    configuration: HeatingConfiguration(standardPlan: plan))
    }

    private func setFireplace(on isOn: Bool, at date: Date) {
        homeManager.fireplaceSwitches.append(FireplaceSwitch(timestamp: date, isOn: isOn))
    }

    private func setWindow(open: Bool, at date: Date) {
        homeManager.storageItems.append(EntityStorageItem(key: window.contactSensorQuery.testKey, timestamp: date, isContactOpen: open))
    }

    /// The server switched the radiator off for `reason` at `date`.
    private func seedOff(reason: HeatingWriteReason, at date: Date) {
        homeManager.heatingWrites.append(seededWrite(timestamp: date, action: .setHeating(left.heatingQuery.testKey, active: false), reason: reason))
    }

    private func change(_ id: PropertyKey) -> HomeEvent {
        .change(entity: homeManager.storageItems.last { $0.key == id }.unwrapped)
    }

    /// The change event the server sends after the last switch of the fireplace.
    private func fireplaceEvent() -> HomeEvent {
        .change(entity: homeManager.storageItems.last { $0.key == testFireplaceRoom.stateQuery.testKey }.unwrapped)
    }

    private func targets() -> [Double] {
        homeManager.performedActions.compactMap {
            if case .setTargetTemperature(_, let celsius) = $0.action { return celsius }
            return nil
        }
    }

    @Test("The fireplace on switches the radiators off at once, with reason fireplace")
    func fireplaceOnSwitchesOff() async throws {
        setFireplace(on: true, at: noon)

        #expect(try await room().shouldTrigger(with: fireplaceEvent(), using: homeManager))
        try await room().execute(using: homeManager, now: noon, sleep: { _ in Issue.record("the fireplace has no delay") })

        #expect(homeManager.performedActions.map(\.action) == [.setHeating(left.heatingQuery.testKey, active: false)])
        #expect(homeManager.performedActions.allSatisfy { $0.heating == .fireplace })
    }

    @Test("The fireplace going off returns the room to its plan at once, with reason fireplace")
    func fireplaceOffReturnsToPlan() async throws {
        setFireplace(on: true, at: noon)
        seedOff(reason: .fireplace, at: noon)
        let end = noon.addingTimeInterval(3600)
        setFireplace(on: false, at: end)

        #expect(try await room().shouldTrigger(with: fireplaceEvent(), using: homeManager))
        try await room().execute(using: homeManager, now: end, sleep: { _ in })

        let target = plan.planTarget(at: end).unwrapped
        #expect(targets() == [target])
        #expect(homeManager.performedActions.allSatisfy { $0.heating == .fireplace })
    }

    @Test("Window and fireplace both on: the window closing keeps the room off")
    func windowEndsFireplaceKeeps() async throws {
        setWindow(open: true, at: noon)
        setFireplace(on: true, at: noon.addingTimeInterval(30))
        let closed = noon.addingTimeInterval(600)
        setWindow(open: false, at: closed)

        try await room().execute(using: homeManager, now: closed, sleep: { _ in })

        #expect(targets().isEmpty)
        #expect(homeManager.performedActions.map(\.action) == [.setHeating(left.heatingQuery.testKey, active: false)])
    }

    @Test("Window and fireplace both on: the fireplace going off keeps the room off while the window is open")
    func fireplaceEndsWindowKeeps() async throws {
        setWindow(open: true, at: noon)
        setFireplace(on: true, at: noon.addingTimeInterval(30))
        let end = noon.addingTimeInterval(600)
        setFireplace(on: false, at: end)

        try await room().execute(using: homeManager, now: end, sleep: { _ in })

        #expect(targets().isEmpty)
        #expect(homeManager.performedActions.map(\.action) == [.setHeating(left.heatingQuery.testKey, active: false)])
    }

    @Test("Window and fireplace both on, then both end: the room returns to its plan")
    func bothEnd() async throws {
        setWindow(open: true, at: noon)
        setFireplace(on: true, at: noon.addingTimeInterval(30))
        setFireplace(on: false, at: noon.addingTimeInterval(600))
        seedOff(reason: .window, at: noon.addingTimeInterval(10))
        let last = noon.addingTimeInterval(900)
        setWindow(open: false, at: last)

        #expect(try await room().shouldTrigger(with: change(window.contactSensorQuery.testKey), using: homeManager))
        try await room().execute(using: homeManager, now: last, sleep: { _ in })

        #expect(targets() == [plan.planTarget(at: last).unwrapped])
    }

    @Test("The fireplace going off returns the room to its plan although its own off write was a skipped duplicate")
    func fireplaceEndsAfterDuplicateOff() async throws {
        setWindow(open: true, at: noon)
        seedOff(reason: .window, at: noon.addingTimeInterval(10))
        setFireplace(on: true, at: noon.addingTimeInterval(30))
        // the fireplace now holds the radiator; its setHeating(false) was a duplicate, so nothing was recorded with reason fireplace
        setWindow(open: false, at: noon.addingTimeInterval(60))
        let end = noon.addingTimeInterval(3600)
        setFireplace(on: false, at: end)

        #expect(try await room().shouldTrigger(with: fireplaceEvent(), using: homeManager))
        try await room().execute(using: homeManager, now: end, sleep: { _ in })

        let target = plan.planTarget(at: end).unwrapped
        #expect(targets() == [target])
        #expect(homeManager.performedActions.allSatisfy { $0.heating == .fireplace })
    }

    @Test("An unreachable fireplace switch counts as off: the plan keeps running")
    func unreachableIsOff() async throws {
        // no state of the switch at all
        #expect(try await !room().shouldTrigger(with: .serverStarted, using: homeManager))
        try await room().execute(using: homeManager, now: noon, isDeploy: true, sleep: { _ in })

        #expect(homeManager.performedActions.allSatisfy { if case .setTargetTemperature = $0.action { true } else { $0.action == .setHeating(left.heatingQuery.testKey, active: true) } })
        #expect(targets() == [plan.planTarget(at: noon).unwrapped])
    }

    @Test("A degraded HomeKit does not end the fireplace: the server's own state counts")
    func degradedHomeKitKeepsTheState() async throws {
        setFireplace(on: true, at: noon.addingTimeInterval(-3600))
        homeManager.health = .degraded(reason: "homed dropped the adapter")

        #expect(try await Fireplace.state(of: cellarRoomID, with: homeManager).isOn)
        #expect(try await room().shouldTrigger(with: .serverStarted, using: homeManager))
    }

    @Test("A restart with the fireplace on switches the room off by itself, without a plan write")
    func restartWithFireplaceOn() async throws {
        setFireplace(on: true, at: noon.addingTimeInterval(-3600))

        #expect(try await room().shouldTrigger(with: .serverStarted, using: homeManager))
        try await room().execute(using: homeManager, now: noon, sleep: { _ in })

        #expect(homeManager.performedActions.map(\.action) == [.setHeating(left.heatingQuery.testKey, active: false)])
        #expect(targets().isEmpty)
    }

    @Test("A room that does not list the fireplace ignores it")
    func otherRoomIgnoresFireplace() async throws {
        let plain = RoomHeating("heating-plain", home: testHome, room: "Cellar", radiators: [left], contacts: [.window(window)], configuration: HeatingConfiguration(standardPlan: plan))
        setFireplace(on: true, at: noon)

        #expect(try await !plain.shouldTrigger(with: .change(entity: EntityStorageItem(key: testFireplaceRoom.stateQuery.testKey, timestamp: noon, isFireplaceOn: true)), using: homeManager))
        #expect(try await !plain.shouldTrigger(with: .serverStarted, using: homeManager))
    }

    @Test("The fireplace contact survives the configuration JSON")
    func codable() throws {
        let decoded = try JSONDecoder().decode(AnyAutomation.self, from: JSONEncoder().encode(AnyAutomation.create(from: room())))

        let decodedRoom = try #require(decoded.automation as? RoomHeating)
        #expect(decodedRoom.contacts.map(\.source) == [.window, .fireplace])
    }

    @Test("The fireplace switched off without the server having acted writes nothing")
    func fireplaceOffWithoutOffState() async throws {
        setFireplace(on: true, at: noon)
        setFireplace(on: false, at: noon.addingTimeInterval(60))

        #expect(try await !room().shouldTrigger(with: fireplaceEvent(), using: homeManager))
    }

    @Test("A change of the fireplace entity switches the rooms that list it off at once")
    func fireplaceChangeTriggers() async throws {
        setFireplace(on: true, at: noon)

        #expect(try await room().shouldTrigger(with: fireplaceEvent(), using: homeManager))
    }
}

@Suite("RoomHeating follows the fireplace with some radiators")
@HomeManagerActor
struct RoomHeatingFireplaceRadiatorsTests {
    private let plan = HeatingPlan([
        .init(weekdays: [.monday, .tuesday, .wednesday, .thursday, .friday, .saturday, .sunday],
              switchPoints: [SwitchPoint(hour: 6, targetInC: 21), SwitchPoint(hour: 22, targetInC: 17)])
    ])
    private let fireside = Radiator(query: .init(room: "Cellar", device: "Fireside"))
    private let door = Radiator(query: .init(room: "Cellar", device: "Door"))
    private let window = WindowContactSensor(query: .init(room: "Cellar", device: "Window"))
    private let homeManager = MockHomeAdapter()

    init() {
        homeManager.register(fireside, door, window)
    }
    private let noon = Date(timeIntervalSinceReferenceDate: 800_000_000)   // not at a switch point, whatever the zone is

    private func room() -> RoomHeating {
        RoomHeating("heating-cellar",
                    home: testHome,
                    room: "Cellar",
                    radiators: [fireside, door],
                    contacts: [.window(window), .fireplace(testFireplaceRoom, radiators: [fireside])],
                    configuration: HeatingConfiguration(standardPlan: plan))
    }

    private func setFireplace(on isOn: Bool, at date: Date) {
        homeManager.fireplaceSwitches.append(FireplaceSwitch(timestamp: date, isOn: isOn))
    }

    private func setWindow(open: Bool, at date: Date) {
        homeManager.storageItems.append(EntityStorageItem(key: window.contactSensorQuery.testKey, timestamp: date, isContactOpen: open))
    }

    private func seedOff(_ radiator: Radiator, reason: HeatingWriteReason, at date: Date) {
        homeManager.heatingWrites.append(seededWrite(timestamp: date, action: .setHeating(radiator.heatingQuery.testKey, active: false), reason: reason))
    }

    @Test("The fireplace on switches only the listed radiators off")
    func onlyListedRadiatorsGoOff() async throws {
        setFireplace(on: true, at: noon)

        try await room().execute(using: homeManager, now: noon, sleep: { _ in })

        #expect(homeManager.performedActions.map(\.action) == [.setHeating(fireside.heatingQuery.testKey, active: false)])
        #expect(homeManager.performedActions.allSatisfy { $0.heating == .fireplace })
    }

    @Test("The fireplace going off returns only the listed radiators to the plan")
    func onlyListedRadiatorsReturn() async throws {
        setFireplace(on: true, at: noon)
        seedOff(fireside, reason: .fireplace, at: noon)
        let end = noon.addingTimeInterval(3600)
        setFireplace(on: false, at: end)
        let target = plan.planTarget(at: end).unwrapped

        try await room().execute(using: homeManager, now: end, sleep: { _ in })

        #expect(homeManager.performedActions.map(\.action) == [.setHeating(fireside.heatingQuery.testKey, active: true), .setTargetTemperature(fireside.targetTemperatureQuery.testKey, celsius: target)])
    }

    @Test("An open window switches every radiator off, the fireplace only its own")
    func windowPrecedesPerRadiator() async throws {
        setFireplace(on: true, at: noon)
        setWindow(open: true, at: noon.addingTimeInterval(-60))

        try await room().execute(using: homeManager, now: noon, sleep: { _ in })

        #expect(homeManager.performedActions.map(\.action) == [.setHeating(fireside.heatingQuery.testKey, active: false), .setHeating(door.heatingQuery.testKey, active: false)])
        #expect(homeManager.performedActions.map { $0.heating } == [.window, .window])
    }

    @Test("The window closing while the fireplace burns returns only the radiators the fireplace does not hold")
    func windowEndsFireplaceHoldsItsRadiators() async throws {
        setFireplace(on: true, at: noon)
        setWindow(open: true, at: noon.addingTimeInterval(-60))
        seedOff(fireside, reason: .window, at: noon.addingTimeInterval(-50))
        seedOff(door, reason: .window, at: noon.addingTimeInterval(-50))
        let closed = noon.addingTimeInterval(600)
        setWindow(open: false, at: closed)
        let target = plan.planTarget(at: closed).unwrapped

        try await room().execute(using: homeManager, now: closed, sleep: { _ in })

        #expect(homeManager.performedActions.map(\.action) == [.setHeating(fireside.heatingQuery.testKey, active: false),
                                                              .setHeating(door.heatingQuery.testKey, active: true), .setTargetTemperature(door.targetTemperatureQuery.testKey, celsius: target)])
    }

    @Test("A switch point while the fireplace burns writes the plan to the other radiators and reports the plan target")
    func switchPointMixed() async throws {
        let switchPoint = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 18, hour: 22)) ?? .distantPast
        setFireplace(on: true, at: switchPoint.addingTimeInterval(-3600))

        try await room().execute(using: homeManager, now: switchPoint, sleep: { _ in })

        #expect(homeManager.performedActions.map(\.action) == [.setHeating(fireside.heatingQuery.testKey, active: false),
                                                              .setHeating(door.heatingQuery.testKey, active: true), .setTargetTemperature(door.targetTemperatureQuery.testKey, celsius: 17)])
        #expect(homeManager.storageItems.filter { $0.key == testPlanTargetKey(room: "Cellar") }.map(\.targetTemperatureInC) == [17])
    }

    @Test("A contact without radiators switches all of them off, and the list survives the configuration JSON")
    func codable() throws {
        let all = RoomHeating("a", home: testHome, room: "Cellar", radiators: [fireside, door], contacts: [.fireplace(testFireplaceRoom)], configuration: HeatingConfiguration(standardPlan: plan))
        let decodedAll = try #require(JSONDecoder().decode(AnyAutomation.self, from: JSONEncoder().encode(AnyAutomation.create(from: all))).automation as? RoomHeating)
        let decodedSome = try #require(JSONDecoder().decode(AnyAutomation.self, from: JSONEncoder().encode(AnyAutomation.create(from: room()))).automation as? RoomHeating)

        #expect(decodedAll.contacts.allSatisfy { $0.affects(door) })
        #expect(decodedSome.contacts.map { $0.affects(door) } == [true, false])
        #expect(decodedSome.contacts.map { $0.affects(fireside) } == [true, true])
    }

    @Test("A configuration deployed before the radiator list existed still decodes")
    func oldJSON() throws {
        let encoded = try JSONEncoder().encode(RoomContact.fireplace(testFireplaceRoom))
        let json = try #require(String(data: encoded, encoding: .utf8))
        #expect(!json.contains("radiators"))   // nothing new on the wire while it is unset
        let contact = try JSONDecoder().decode(RoomContact.self, from: encoded)
        #expect(contact.affects(door))
    }

    @Test("A fireplace contact with the radiators it switches off survives the configuration JSON")
    func switchJSON() throws {
        let json = try JSONEncoder().encode(RoomContact.fireplace(testFireplaceRoom, radiators: [fireside]))
        let contact = try JSONDecoder().decode(RoomContact.self, from: json)

        #expect(contact.source == .fireplace)
        #expect(contact.affects(fireside))
        #expect(!contact.affects(door))
    }
}

@Suite("FireplaceTimeout automation: the fireplace question")
@HomeManagerActor
struct FireplaceTimeoutTests {
    private let homeManager = MockHomeAdapter()
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let maxDuration = Fireplace.maxDuration
    private let answerTimeout = Fireplace.answerTimeout

    private func setFireplace(on isOn: Bool, at date: Date) {
        homeManager.fireplaceSwitches.append(FireplaceSwitch(timestamp: date, isOn: isOn))
    }

    private func setQuestion(_ deadline: Deadline, at date: Date) {
        homeManager.storageItems.append(EntityStorageItem(key: testFireplaceRoom.questionQuery.testKey, timestamp: date, deadline: deadline, origin: .server))
    }

    private var question: Deadline? {
        homeManager.storageItems.last { $0.key == testFireplaceRoom.questionQuery.testKey }?.deadline
    }

    /// Runs the automation like the lane does: only when it triggers.
    private func tick(_ timeout: FireplaceTimeout, at now: Date) async throws {
        let event = HomeEvent.time(date: now)
        if try await timeout.shouldTrigger(with: event, using: homeManager) {
            try await timeout.execute(using: homeManager, on: event, now: now)
        }
    }

    @Test("Before the question is due nothing happens")
    func beforeTheQuestion() async throws {
        setFireplace(on: true, at: start)

        #expect(try await !FireplaceTimeout(room: testFireplaceRoom).shouldTrigger(with: .time(date: start.addingTimeInterval(maxDuration - 60)), using: homeManager))
    }

    @Test("After the maximum duration the server asks with a Live Activity and leaves the fireplace on")
    func asks() async throws {
        setFireplace(on: true, at: start)
        let now = start.addingTimeInterval(maxDuration)

        try await tick(FireplaceTimeout(room: testFireplaceRoom), at: now)

        #expect(homeManager.fireplaceSwitches.last?.isOn == true)
        #expect(question == .overdue(since: Date(timeIntervalSince1970: now.timeIntervalSince1970)))
        let started = try #require(homeManager.sentLiveActivities.first)
        #expect(homeManager.sentLiveActivities.count == 1)
        #expect(started.activityName == FireplaceContentState.activityTypeName)
        #expect(started.options.priority == .high)
        #expect(started.options.alert?.title == "Ist der Kamin noch an?")
        let contentState = try #require(started.contentState as? FireplaceContentState)
        #expect(contentState.since == start)
        #expect(abs(contentState.endsAt.timeIntervalSince(now.addingTimeInterval(answerTimeout))) < 0.001)
        #expect(homeManager.sentNotifications.isEmpty)
        #expect(try await Fireplace.state(of: cellarRoomID, with: homeManager).isAsking)
    }

    @Test("The question is asked once, however many ticks follow")
    func asksOnce() async throws {
        setFireplace(on: true, at: start)
        let timeout = FireplaceTimeout(room: testFireplaceRoom)

        for minute in 0..<5 {
            try await tick(timeout, at: start.addingTimeInterval(maxDuration + Double(minute) * 60))
        }

        #expect(homeManager.sentLiveActivities.count == 1)
    }

    @Test("Without an answer the server switches the fireplace off after the answer timeout, with a push")
    func endsWithoutAnswer() async throws {
        setFireplace(on: true, at: start)
        let timeout = FireplaceTimeout(room: testFireplaceRoom)
        try await tick(timeout, at: start.addingTimeInterval(maxDuration))

        try await tick(timeout, at: start.addingTimeInterval(maxDuration + answerTimeout - 60))
        #expect(homeManager.fireplaceSwitches.last?.isOn == true)

        try await tick(timeout, at: start.addingTimeInterval(maxDuration + answerTimeout))
        #expect(homeManager.fireplaceSwitches.last?.isOn == false)
        #expect(homeManager.storageItems.last { $0.key == testFireplaceRoom.stateQuery.testKey }?.origin == .server)
        #expect(homeManager.performedActions.isEmpty)
        #expect(homeManager.sentNotifications.map(\.title) == ["Kamin aus"])
        #expect(homeManager.sentNotifications.first?.id == Fireplace.notificationId(for: testFireplaceRoom))
    }

    @Test("The switch-off closes the question and ends the Live Activity on every device")
    func offEndsTheQuestion() async throws {
        setFireplace(on: true, at: start)
        setQuestion(.overdue(since: start.addingTimeInterval(maxDuration)), at: start.addingTimeInterval(maxDuration))
        setFireplace(on: false, at: start.addingTimeInterval(maxDuration + 60))
        let timeout = FireplaceTimeout(room: testFireplaceRoom)
        let change = HomeEvent.change(entity: try #require(homeManager.storageItems.last { $0.key == testFireplaceRoom.stateQuery.testKey }))

        #expect(try await timeout.shouldTrigger(with: change, using: homeManager))
        try await timeout.execute(using: homeManager, on: change, now: start.addingTimeInterval(maxDuration + 60))

        #expect(question == Deadline.none)
        #expect(homeManager.endedLiveActivities == [FireplaceContentState.activityTypeName])
        #expect(homeManager.sentNotifications.isEmpty)
    }

    @Test("\"Ja\" sets the next question ahead and ends the Live Activity on every device")
    func yesAsksAgainLater() async throws {
        setFireplace(on: true, at: start)
        setQuestion(.overdue(since: start.addingTimeInterval(maxDuration)), at: start.addingTimeInterval(maxDuration))
        let answeredAt = start.addingTimeInterval(maxDuration + 300)
        // what `POST /heating/fireplace/answer` writes for "Ja"
        setQuestion(.running(until: answeredAt.addingTimeInterval(maxDuration)), at: answeredAt)
        let timeout = FireplaceTimeout(room: testFireplaceRoom)
        let change = HomeEvent.change(entity: try #require(homeManager.storageItems.last { $0.key == testFireplaceRoom.questionQuery.testKey }))

        #expect(try await timeout.shouldTrigger(with: change, using: homeManager))
        try await timeout.execute(using: homeManager, on: change, now: answeredAt)

        #expect(homeManager.endedLiveActivities == [FireplaceContentState.activityTypeName])
        #expect(homeManager.fireplaceSwitches.last?.isOn == true)
        let state = try await Fireplace.state(of: cellarRoomID, with: homeManager)
        #expect(!state.isAsking)
        #expect(state.asksAt == answeredAt.addingTimeInterval(maxDuration))

        // past the old end nothing happens, at the new question it asks again
        try await tick(timeout, at: start.addingTimeInterval(maxDuration + answerTimeout))
        #expect(homeManager.fireplaceSwitches.last?.isOn == true)
        #expect(homeManager.sentLiveActivities.isEmpty)
        try await tick(timeout, at: answeredAt.addingTimeInterval(maxDuration))
        #expect(homeManager.sentLiveActivities.count == 1)
    }

    @Test("The question just asked is no answer: its change ends nothing")
    func ownQuestionEndsNothing() async throws {
        setFireplace(on: true, at: start)
        let timeout = FireplaceTimeout(room: testFireplaceRoom)
        let now = start.addingTimeInterval(maxDuration)
        try await tick(timeout, at: now)
        let change = HomeEvent.change(entity: try #require(homeManager.storageItems.last { $0.key == testFireplaceRoom.questionQuery.testKey }))

        try await timeout.execute(using: homeManager, on: change, now: now)

        #expect(homeManager.endedLiveActivities.isEmpty)
        #expect(homeManager.sentLiveActivities.count == 1)
    }

    @Test("A fireplace switched off and on again after the end trigger is not ended by that run")
    func restartAfterTheTrigger() async throws {
        setFireplace(on: true, at: start)
        setQuestion(.overdue(since: start.addingTimeInterval(maxDuration)), at: start.addingTimeInterval(maxDuration))
        let now = start.addingTimeInterval(maxDuration + answerTimeout)
        #expect(try await FireplaceTimeout(room: testFireplaceRoom).shouldTrigger(with: .time(date: now), using: homeManager))
        // the app ends the fireplace and starts it again: the stored switch-on time is new
        let restartedAt = now.addingTimeInterval(-10)
        setFireplace(on: false, at: restartedAt.addingTimeInterval(-1))
        setFireplace(on: true, at: restartedAt)

        try await FireplaceTimeout(room: testFireplaceRoom).execute(using: homeManager, on: .time(date: now), now: now)

        #expect(homeManager.fireplaceSwitches.last == FireplaceSwitch(timestamp: restartedAt, isOn: true))
        #expect(homeManager.sentNotifications.isEmpty)
    }

    @Test("A question of an earlier fire does not count for a new one")
    func oldQuestionIsIgnored() async throws {
        setFireplace(on: true, at: start)
        setQuestion(.overdue(since: start.addingTimeInterval(maxDuration)), at: start.addingTimeInterval(maxDuration))
        setFireplace(on: false, at: start.addingTimeInterval(maxDuration + 60))
        let again = start.addingTimeInterval(maxDuration + 120)
        setFireplace(on: true, at: again)

        let state = try await Fireplace.state(of: cellarRoomID, with: homeManager)
        #expect(!state.isAsking)
        #expect(state.asksAt == again.addingTimeInterval(maxDuration))
    }

    @Test("A fireplace that is off is left alone")
    func offStaysOff() async throws {
        setFireplace(on: true, at: start.addingTimeInterval(-60))
        setFireplace(on: false, at: start)

        #expect(try await !FireplaceTimeout(room: testFireplaceRoom).shouldTrigger(with: .time(date: start.addingTimeInterval(maxDuration * 2)), using: homeManager))
    }

    @Test("A fireplace never switched is off: no question, no end, no push")
    func neverSwitched() async throws {
        try await FireplaceTimeout(room: testFireplaceRoom).execute(using: homeManager, on: .time(date: start), now: start.addingTimeInterval(maxDuration * 2))

        #expect(homeManager.fireplaceSwitches.isEmpty)
        #expect(homeManager.sentNotifications.isEmpty)
        #expect(homeManager.sentLiveActivities.isEmpty)
        #expect(homeManager.endedLiveActivities.isEmpty)
    }

    @Test("The question is the stored switch-on time plus the maximum duration, the end the answer timeout later")
    func times() async throws {
        setFireplace(on: true, at: start)

        let state = try await Fireplace.state(of: cellarRoomID, with: homeManager)
        #expect(state == FireplaceState(isOn: true, since: start))
        #expect(state.asksAt == start.addingTimeInterval(maxDuration))
        #expect(state.endsAt == start.addingTimeInterval(maxDuration + answerTimeout))
    }

    @Test("Another clock event does not trigger it, a change of another entity neither")
    func onlyItsTriggers() async throws {
        setFireplace(on: true, at: start.addingTimeInterval(-maxDuration * 2))

        #expect(try await !FireplaceTimeout(room: testFireplaceRoom).shouldTrigger(with: .sunrise(testHome), using: homeManager))
        let other = EntityStorageItem(key: testKey(placeId: "Cellar", name: "Window", characteristicsName: nil, characteristic: .contactSensor),
                                      isContactOpen: true)
        #expect(try await !FireplaceTimeout(room: testFireplaceRoom).shouldTrigger(with: .change(entity: other), using: homeManager))
    }

    @Test("The question is a deadline, but the window Live Activity does not take it for a window")
    func questionIsNoWindow() async throws {
        let item = EntityStorageItem(key: testFireplaceRoom.questionQuery.testKey, deadline: .overdue(since: start), origin: .server)
        homeManager.storageItems.append(item)

        #expect(!WindowContentState.isWindowDeadline(testFireplaceRoom.questionQuery.testKey))
        #expect(try await !WindowProjection().shouldTrigger(with: .change(entity: item), using: homeManager))
        #expect(await homeManager.getWindowContentState().windows.isEmpty)
    }

    @Test("It survives the configuration JSON")
    func codable() throws {
        let decoded = try JSONDecoder().decode(AnyAutomation.self, from: JSONEncoder().encode(AnyAutomation.create(from: FireplaceTimeout(room: testFireplaceRoom))))
        let timeout = try #require(decoded.automation as? FireplaceTimeout)
        #expect(timeout.name == "fireplace-timeout-Zuhause-Cellar")
        #expect(timeout.room == testFireplaceRoom)
    }
}

@Suite("Fireplace entity")
@HomeManagerActor
struct FireplaceSwitchTests {
    private let homeManager = MockHomeAdapter()
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test("The fireplace is a server-owned switch the app may set")
    func entity() {
        #expect(testFireplaceRoom.stateQuery.testKey.isServerOwned)
        #expect(ValueDescriptor.descriptor(for: testFireplaceRoom.stateQuery.testKey.type).isSettableFromApp == true)
    }

    @Test("On since its last change, no HomeKit command, the end derived from the start")
    func on() async throws {
        homeManager.fireplaceSwitches.append(FireplaceSwitch(timestamp: start, isOn: true))

        #expect(try await Fireplace.state(of: cellarRoomID, with: homeManager) == FireplaceState(isOn: true, since: start))
        #expect(try await Fireplace.state(of: cellarRoomID, with: homeManager).asksAt == start.addingTimeInterval(Fireplace.maxDuration))
        #expect(homeManager.performedActions.isEmpty)
    }

    @Test("Switched off ends it at once")
    func off() async throws {
        homeManager.fireplaceSwitches += [FireplaceSwitch(timestamp: start, isOn: true), FireplaceSwitch(timestamp: start.addingTimeInterval(60), isOn: false)]

        #expect(try await Fireplace.state(of: cellarRoomID, with: homeManager) == .off)
    }

    @Test("A fireplace never switched is off")
    func neverSwitched() async throws {
        #expect(try await Fireplace.state(of: cellarRoomID, with: homeManager) == .off)
    }

    @Test("The question and the end the server names win over the ones derived from the start")
    func namedEnd() {
        let named = Date(timeIntervalSinceReferenceDate: 900_000_000)
        #expect(FireplaceState(isOn: true, since: start, endsAt: named).endsAt == named)
        #expect(FireplaceState(isOn: true, since: start, asksAt: named).asksAt == named)
        #expect(FireplaceState(isOn: true, since: start, asksAt: named).endsAt == named.addingTimeInterval(Fireplace.answerTimeout))
        #expect(FireplaceState(isOn: true, since: start).asksAt == start.addingTimeInterval(Fireplace.maxDuration))
        #expect(FireplaceState(isOn: true, since: start).endsAt == start.addingTimeInterval(Fireplace.maxDuration + Fireplace.answerTimeout))
    }
}

/// The id of the room with the fireplace of the tests (`testFireplaceRoom`).
private var cellarRoomID: RoomID { TestIDs.shared.roomID(home: testHome, room: "Cellar") }
