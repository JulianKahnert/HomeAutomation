//
//  FireplaceReminderTests.swift
//  HomeAutomationKitTests
//

import Foundation
@testable import HAImplementations
import HAModels
import Testing

@Suite("FireplaceReminder automation")
@HomeManagerActor
struct FireplaceReminderTests {
    private let sensor = FunctionQuery(home: testHome, room: "Keller", kind: .temperatureSensor, device: "Raumsensor")
    private let target = FunctionQuery(home: testHome, room: "Keller", kind: .targetTemperature, device: "Raumsensor")
    private let homeManager = MockHomeAdapter()

    init() {
        homeManager.register(sensor)
    }
    private let now = Date()
    private let minute: TimeInterval = 60

    private func reading(_ celsius: Double, minutesAgo: Double) -> EntityStorageItem {
        EntityStorageItem(key: sensor.testKey, timestamp: now.addingTimeInterval(-minutesAgo * minute), temperatureInC: Measurement(value: celsius, unit: .celsius))
    }

    /// Feeds the readings in order into the history and returns the newest as the change event.
    private func feed(_ readings: [EntityStorageItem]) -> HomeEvent {
        homeManager.storageItems.append(contentsOf: readings)
        return .change(entity: readings.last.unwrapped)
    }

    private func reminder() -> FireplaceReminder {
        FireplaceReminder(room: testFireplaceRoom, roomSensor: sensor)
    }

    @Test("A rise of the threshold within the window triggers")
    func risesEnough() async throws {
        let event = feed([reading(18.0, minutesAgo: 25), reading(19.0, minutesAgo: 0)])

        #expect(try await reminder().shouldTrigger(with: event, using: homeManager))
    }

    @Test("A rise up to the radiator's target does not trigger, a rise above it does")
    func risesOnlyAboveTarget() async throws {
        homeManager.register(target)
        homeManager.storageItems.append(EntityStorageItem(key: target.testKey, timestamp: now.addingTimeInterval(-60 * minute), targetTemperatureInC: 22))

        let heatingUp = feed([reading(21.0, minutesAgo: 25), reading(22.0, minutesAgo: 0)])
        #expect(try await !reminder().shouldTrigger(with: heatingUp, using: homeManager))

        let aboveTarget = feed([reading(22.5, minutesAgo: 1)] + [reading(23.0, minutesAgo: 0)])
        #expect(try await reminder().shouldTrigger(with: aboveTarget, using: homeManager))
    }

    @Test("A smaller rise does not trigger")
    func risesTooLittle() async throws {
        let event = feed([reading(18.0, minutesAgo: 25), reading(18.9, minutesAgo: 0)])

        #expect(try await !reminder().shouldTrigger(with: event, using: homeManager))
    }

    @Test("A rise slower than the window does not trigger")
    func risesTooSlowly() async throws {
        let event = feed([reading(17.0, minutesAgo: 120), reading(18.5, minutesAgo: 40), reading(19.0, minutesAgo: 0)])

        #expect(try await !reminder().shouldTrigger(with: event, using: homeManager))
    }

    @Test("A fall does not trigger")
    func falls() async throws {
        let event = feed([reading(21.0, minutesAgo: 25), reading(19.0, minutesAgo: 0)])

        #expect(try await !reminder().shouldTrigger(with: event, using: homeManager))
    }

    @Test("Another entity does not trigger")
    func otherEntity() async throws {
        let other = EntityStorageItem(key: testKey(placeId: "Keller", name: "Anderer", characteristicsName: nil, characteristic: .temperatureSensor),
                                      temperatureInC: Measurement(value: 30, unit: .celsius))

        #expect(try await !reminder().shouldTrigger(with: .change(entity: other), using: homeManager))
        #expect(try await !reminder().shouldTrigger(with: .sunrise(testHome), using: homeManager))
    }

    @Test("No push while the fireplace is already on")
    func fireplaceOn() async throws {
        homeManager.fireplaceSwitches.append(FireplaceSwitch(timestamp: now.addingTimeInterval(-600), isOn: true))
        let event = feed([reading(18.0, minutesAgo: 25), reading(20.0, minutesAgo: 0)])

        #expect(try await !reminder().shouldTrigger(with: event, using: homeManager))
    }

    @Test("A fireplace that is off does not hold the push back")
    func fireplaceOff() async throws {
        homeManager.fireplaceSwitches += [FireplaceSwitch(timestamp: now.addingTimeInterval(-1200), isOn: true), FireplaceSwitch(timestamp: now.addingTimeInterval(-600), isOn: false)]
        let event = feed([reading(18.0, minutesAgo: 25), reading(20.0, minutesAgo: 0)])

        #expect(try await reminder().shouldTrigger(with: event, using: homeManager))
    }

    @Test("The reminder is a Live Activity with an alert, the reminder kind and a stale date 30 minutes ahead, and no plain push")
    func sendsLiveActivity() async throws {
        let sentAt = Date(timeIntervalSince1970: 1_800_000_000)
        try await reminder().execute(using: homeManager, on: nil, now: sentAt)

        let started = try #require(homeManager.sentLiveActivities.first)
        #expect(started.activityName == FireplaceContentState.activityTypeName)
        let state = try #require(started.contentState as? FireplaceContentState)
        #expect(state.kind == .reminder)
        #expect(state.endsAt == sentAt.addingTimeInterval(Fireplace.answerTimeout))
        #expect(started.options.alert == .init(title: "Ist der Kamin an?", body: "Dann schaltet der Server die Heizkörper aus."))
        #expect(started.options.staleDate == state.endsAt)
        #expect(started.options.priority == .high)
        #expect(homeManager.sentNotifications.isEmpty)
        #expect(homeManager.performedActions.isEmpty)
    }

    @Test("After a reminder the next one waits for the minimum interval")
    func rateLimitAfterLiveActivity() async throws {
        let automation = reminder()
        let event = feed([reading(18.0, minutesAgo: 25), reading(20.0, minutesAgo: 0)])
        try await automation.execute(using: homeManager, on: nil, now: now)

        #expect(try await !automation.shouldTrigger(with: event, using: homeManager))
    }

    @Test("The reminder ends on every device 30 minutes after it was sent, and not before or long after")
    func endsAfterThirtyMinutes() async throws {
        let automation = reminder()
        let sent = Date()
        homeManager.notificationDates[Fireplace.reminderNotificationId(for: testFireplaceRoom)] = sent

        #expect(try await !automation.shouldTrigger(with: .time(date: sent.addingTimeInterval(29 * minute)), using: homeManager))
        #expect(try await automation.shouldTrigger(with: .time(date: sent.addingTimeInterval(30 * minute)), using: homeManager))
        #expect(try await !automation.shouldTrigger(with: .time(date: sent.addingTimeInterval(40 * minute)), using: homeManager))

        try await automation.execute(using: homeManager, on: .time(date: sent.addingTimeInterval(30 * minute)), now: sent)
        #expect(homeManager.endedLiveActivities == [FireplaceContentState.activityTypeName])
        #expect(homeManager.sentLiveActivities.isEmpty)
        #expect(homeManager.performedActions.isEmpty)
    }

    @Test("Without a reminder sent, a clock event ends nothing")
    func noEndWithoutReminder() async throws {
        #expect(try await !reminder().shouldTrigger(with: .time(date: now), using: homeManager))
    }

    @Test("Switching the fireplace on ends the reminder on every device, switching it off changes nothing")
    func fireplaceOnEndsReminder() async throws {
        let automation = reminder()
        let key = testFireplaceRoom.stateQuery.testKey
        homeManager.register(testFireplaceRoom.stateQuery)
        let switchedOn = HomeEvent.change(entity: EntityStorageItem(key: key, timestamp: now, isFireplaceOn: true))
        let switchedOff = HomeEvent.change(entity: EntityStorageItem(key: key, timestamp: now, isFireplaceOn: false))
        homeManager.notificationDates[Fireplace.reminderNotificationId(for: testFireplaceRoom)] = now.addingTimeInterval(-10 * minute)

        #expect(try await automation.shouldTrigger(with: switchedOn, using: homeManager))
        #expect(try await !automation.shouldTrigger(with: switchedOff, using: homeManager))

        try await automation.execute(using: homeManager, on: switchedOn, now: now)
        #expect(homeManager.endedLiveActivities == [FireplaceContentState.activityTypeName])
        #expect(homeManager.sentLiveActivities.isEmpty)
    }

    @Test("The end of a sent reminder is delivered once, not on every clock event of the grace period")
    func endIsDeliveredOnce() async throws {
        let automation = reminder()
        let sent = Date()
        homeManager.notificationDates[Fireplace.reminderNotificationId(for: testFireplaceRoom)] = sent
        let first = HomeEvent.time(date: sent.addingTimeInterval(30 * minute))

        #expect(try await automation.shouldTrigger(with: first, using: homeManager))
        try await automation.execute(using: homeManager, on: first, now: sent)

        #expect(try await !automation.shouldTrigger(with: .time(date: sent.addingTimeInterval(31 * minute)), using: homeManager))

        // a new reminder gets its own end
        let next = sent.addingTimeInterval(3 * 3600)
        homeManager.notificationDates[Fireplace.reminderNotificationId(for: testFireplaceRoom)] = next
        #expect(try await automation.shouldTrigger(with: .time(date: next.addingTimeInterval(30 * minute)), using: homeManager))
    }

    @Test("A fireplace switched on ends only a reminder that is outstanding")
    func fireplaceOnWithoutOutstandingReminder() async throws {
        let automation = reminder()
        let id = Fireplace.reminderNotificationId(for: testFireplaceRoom)
        homeManager.register(testFireplaceRoom.stateQuery)
        let switchedOn = HomeEvent.change(entity: EntityStorageItem(key: testFireplaceRoom.stateQuery.testKey, timestamp: now, isFireplaceOn: true))

        // no reminder was ever sent
        #expect(try await !automation.shouldTrigger(with: switchedOn, using: homeManager))
        // the reminder is older than the answer timeout
        homeManager.notificationDates[id] = now.addingTimeInterval(-31 * minute)
        #expect(try await !automation.shouldTrigger(with: switchedOn, using: homeManager))
        // outstanding, then ended by the answer: the next switch-on ends nothing
        homeManager.notificationDates[id] = now.addingTimeInterval(-5 * minute)
        #expect(try await automation.shouldTrigger(with: switchedOn, using: homeManager))
        try await automation.execute(using: homeManager, on: switchedOn, now: now)
        #expect(try await !automation.shouldTrigger(with: switchedOn, using: homeManager))
    }

    @Test("The reminder never writes a state: the answer \"Nein\" and the timeout leave the fireplace as it is")
    func neverSwitches() async throws {
        let automation = reminder()
        try await automation.execute(using: homeManager, on: nil, now: now)
        try await automation.execute(using: homeManager, on: .time(date: now.addingTimeInterval(30 * minute)), now: now)

        #expect(homeManager.performedActions.isEmpty)
        #expect(homeManager.storageItems.isEmpty)
    }

    @Test("After a push the next one waits for the rate limit")
    func rateLimit() async throws {
        let automation = reminder()
        let event = feed([reading(18.0, minutesAgo: 25), reading(20.0, minutesAgo: 0)])
        try await automation.execute(using: homeManager)

        #expect(try await !automation.shouldTrigger(with: event, using: homeManager))
    }

    @Test("A second push within two hours of the last one is blocked, one after two hours is sent")
    func rateLimitIsTwoHours() async throws {
        let automation = reminder()
        let event = feed([reading(18.0, minutesAgo: 25), reading(20.0, minutesAgo: 0)])

        homeManager.notificationDates[Fireplace.reminderNotificationId(for: testFireplaceRoom)] = now.addingTimeInterval(-119 * minute)
        #expect(try await !automation.shouldTrigger(with: event, using: homeManager))

        homeManager.notificationDates[Fireplace.reminderNotificationId(for: testFireplaceRoom)] = now.addingTimeInterval(-121 * minute)
        #expect(try await automation.shouldTrigger(with: event, using: homeManager))
    }

    @Test("The rate limit follows the configured interval")
    func rateLimitFollowsConfiguration() async throws {
        let automation = FireplaceReminder(room: testFireplaceRoom, roomSensor: sensor, minInterval: 600)
        let event = feed([reading(18.0, minutesAgo: 25), reading(20.0, minutesAgo: 0)])

        homeManager.notificationDates[Fireplace.reminderNotificationId(for: testFireplaceRoom)] = now.addingTimeInterval(-9 * minute)
        #expect(try await !automation.shouldTrigger(with: event, using: homeManager))
        homeManager.notificationDates[Fireplace.reminderNotificationId(for: testFireplaceRoom)] = now.addingTimeInterval(-11 * minute)
        #expect(try await automation.shouldTrigger(with: event, using: homeManager))
    }

    @Test("The end push of the fireplace does not count against the rate limit")
    func otherPushIgnored() async throws {
        await homeManager.deliver(.push(title: "Kamin aus", message: "", id: Fireplace.notificationId(for: testFireplaceRoom)))
        let event = feed([reading(18.0, minutesAgo: 25), reading(20.0, minutesAgo: 0)])

        #expect(try await reminder().shouldTrigger(with: event, using: homeManager))
    }

    @Test("Threshold, window and rate limit are configurable and survive the configuration JSON")
    func codable() throws {
        let custom = FireplaceReminder(room: testFireplaceRoom, roomSensor: sensor, riseInC: 2, window: 600, minInterval: 60)
        let decoded = try JSONDecoder().decode(AnyAutomation.self, from: JSONEncoder().encode(AnyAutomation.create(from: custom)))

        let result = try #require(decoded.automation as? FireplaceReminder)
        #expect(result.riseInC == 2)
        #expect(result.window == 600)
        #expect(result.minInterval == 60)
        #expect(Set(result.getQueries()) == [sensor])
        #expect(FireplaceReminder(room: testFireplaceRoom, roomSensor: sensor).riseInC == 1.0)
        #expect(FireplaceReminder(room: testFireplaceRoom, roomSensor: sensor).window == 30 * 60)
        #expect(FireplaceReminder(room: testFireplaceRoom, roomSensor: sensor).minInterval == 2 * 3600)
    }
}
