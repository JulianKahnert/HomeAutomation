//
//  HeatingEventsTests.swift
//  HomeAutomationKit
//

import Foundation
import HAApplicationLayer
import HAModels
import Testing

@Suite("HeatingRoomDetailBuilder events")
struct HeatingEventsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let heating = testKey(placeId: "Bad", name: "Thermo", characteristicsName: nil, characteristic: .heating)
    private let target = testKey(placeId: "Bad", name: "Thermo", characteristicsName: nil, characteristic: .targetTemperature)
    private let temp = testKey(placeId: "Bad", name: "Thermo", characteristicsName: nil, characteristic: .temperatureSensor)
    private let valve = testKey(placeId: "Bad", name: "Thermo", characteristicsName: nil, characteristic: .valvePosition)
    private let window = testKey(placeId: "Bad", name: "Fenster", characteristicsName: nil, characteristic: .contactSensor)
    private let fireplace = testFireplaceRoom.stateQuery.testKey

    private func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }

    private func sources(contacts: [HeatingRoomSources.Contact] = []) -> HeatingRoomSources {
        HeatingRoomSources(roomID: TestIDs.shared.roomID(home: testHome, room: "Bad"),
                           name: "Bad",
                           radiators: [.init(name: "Thermo", temperatureKey: temp, valvePositionKey: valve, targetTemperatureKey: target, functions: [heating.function.unwrapped])],
                                                      plan: nil,
                           contacts: contacts)
    }

    private var windowContact: HeatingRoomSources.Contact { .init(source: .window, name: "Fenster", key: window) }
    private var fireplaceContact: HeatingRoomSources.Contact { .init(source: .fireplace, name: "Kamin", key: fireplace) }

    private func write(_ reason: HeatingWriteReason, _ minutes: Double, target value: Double? = nil, active: Bool? = nil, plan: Double? = nil) -> HeatingFixture {
        let action: HomeManagableAction = value.map { .setTargetTemperature(target, celsius: $0) } ?? .setHeating(heating, active: active ?? false)
        return HeatingFixture(timestamp: ago(minutes), action: action, reason: reason, planTargetInC: plan)
    }

    private func events(_ items: [EntityStorageItem] = [],
                        writes: [HeatingFixture] = [],
                        contacts: [HeatingRoomSources.Contact] = [],
                        range: HeatingRange = .day) async throws -> [HeatingEvent] {
        let builder = HeatingRoomDetailBuilder(storage: MockStorageRepository(items: items),
                                               journal: seededJournal(writes),
                                               now: { now })
        return try await builder.detail(for: sources(contacts: contacts), range: range).events
    }

    @Test("a plan write becomes one plan event for all radiators written at once")
    func plan() async throws {
        let found = try await events(writes: [write(.plan, 60, active: true, plan: 21), write(.plan, 60, target: 21, plan: 21)])
        #expect(found.count == 1)
        #expect(found[0].source == .plan)
        #expect(found[0].start == ago(60))
        #expect(found[0].end == nil)
        #expect(found[0].title.contains("21"))
        #expect(!found[0].reason.isEmpty)
    }

    @Test("a plan target reported without sending it is no event and no manual change")
    func unsentPlanTarget() async throws {
        let planTarget = EntityStorageItem(key: testPlanTargetKey(room: "Bad"), timestamp: ago(60), targetTemperatureInC: 17, origin: .server)
        let items = [EntityStorageItem(key: target, timestamp: ago(120), targetTemperatureInC: 21), planTarget]   // the radiator was not told

        #expect(try await events(items).isEmpty)
    }

    @Test("the plan target of a plan event comes from the plan-target history, not from the written value")
    func planTargetFromHistory() async throws {
        let planTarget = EntityStorageItem(key: testPlanTargetKey(room: "Bad"), timestamp: ago(60), targetTemperatureInC: 22, origin: .server)
        let found = try await events([planTarget], writes: [write(.plan, 60, target: 21)])

        #expect(found.map(\.source) == [.plan])
        #expect(found[0].title == "Plan 22,0 °C")
    }

    @Test("a plan target reported after the cluster began does not count")
    func laterPlanTargetIgnored() async throws {
        let later = EntityStorageItem(key: testPlanTargetKey(room: "Bad"), timestamp: ago(30), targetTemperatureInC: 25, origin: .server)
        let earlier = EntityStorageItem(key: testPlanTargetKey(room: "Bad"), timestamp: ago(120), targetTemperatureInC: 20, origin: .server)
        let found = try await events([earlier, later], writes: [write(.window, 60, target: 19)] + [write(.system, 60, target: 19)])

        #expect(found.first { $0.source == .system }?.reason.contains("20,0 °C") == true)
    }

    @Test("two events of one source in the same second do not share an id")
    func idsAreUnique() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let first = HeatingEvent(source: .observed, title: "Von Hand: 25,0 °C", reason: "Thermo A steht auf 25,0 °C", start: start)
        let second = HeatingEvent(source: .observed, title: "Von Hand: 25,0 °C", reason: "Thermo B steht auf 25,0 °C", start: start.addingTimeInterval(0.4))

        #expect(first.id != second.id)
        #expect(first.id == HeatingEvent(source: .observed, title: first.title, reason: first.reason, start: start).id)
    }

    @Test("a system write becomes a system event")
    func system() async throws {
        let found = try await events(writes: [write(.system, 30, target: 19, plan: 19)])
        #expect(found.map(\.source) == [.system])
    }

    @Test("a window open for a while is an event with a duration, from the contact's history")
    func windowDuration() async throws {
        let items = [EntityStorageItem(key: window, timestamp: ago(90), isContactOpen: true),
                     EntityStorageItem(key: window, timestamp: ago(40), isContactOpen: false)]
        let found = try await events(items, writes: [write(.window, 85, active: false), write(.window, 40, target: 21, plan: 21)], contacts: [windowContact])
        #expect(found.count == 1)
        #expect(found[0].source == .window)
        #expect(found[0].start == ago(90))
        #expect(found[0].end == ago(40))
    }

    @Test("a window opened shortly, without a write, is no event")
    func shortWindow() async throws {
        let items = [EntityStorageItem(key: window, timestamp: ago(90), isContactOpen: true),
                     EntityStorageItem(key: window, timestamp: ago(89), isContactOpen: false)]
        #expect(try await events(items, contacts: [windowContact]).isEmpty)
    }

    @Test("a window still open has no end")
    func windowOpen() async throws {
        let items = [EntityStorageItem(key: window, timestamp: ago(20), isContactOpen: true)]
        let found = try await events(items, writes: [write(.window, 15, active: false)], contacts: [windowContact])
        #expect(found.first?.end == nil)
    }

    @Test("the fireplace is an event with a duration and its own reason")
    func fireplaceEvent() async throws {
        let items = [EntityStorageItem(key: fireplace, timestamp: ago(200), isFireplaceOn: true),
                     EntityStorageItem(key: fireplace, timestamp: ago(80), isFireplaceOn: false)]
        let found = try await events(items, writes: [write(.fireplace, 200, active: false)], contacts: [fireplaceContact])
        #expect(found.map(\.source) == [.fireplace])
        #expect(found[0].start == ago(200))
        #expect(found[0].end == ago(80))
    }

    @Test("a fireplace the server ended says the timeout ended it, one the app switched off does not")
    func fireplaceTimeout() async throws {
        func closed(by origin: Origin) -> [EntityStorageItem] {
            var off = EntityStorageItem(key: fireplace, timestamp: ago(120), isFireplaceOn: false)
            off.origin = origin
            return [EntityStorageItem(key: fireplace, timestamp: ago(120 + Fireplace.maxDuration / 60), isFireplaceOn: true), off]
        }
        let byServer = try await events(closed(by: .server), contacts: [fireplaceContact], range: .week)
        #expect(byServer.first?.reason.contains("Zeitablauf") == true)
        let byApp = try await events(closed(by: .app), contacts: [fireplaceContact], range: .week)
        #expect(byApp.first?.reason.contains("Zeitablauf") == false)
    }

    @Test("without contacts, window and fireplace writes still give pins")
    func writesWithoutContacts() async throws {
        let found = try await events(writes: [write(.window, 50, active: false), write(.fireplace, 20, active: false)])
        #expect(found.map(\.source) == [.window, .fireplace])
    }

    @Test("without a contact the fireplace writes of the real Kueche evening become one interval, the on write has no area of its own")
    func fireplaceWritesInterval() async throws {
        let writes = [write(.fireplace, 270, active: false), write(.fireplace, 248, active: false),
                      write(.fireplace, 186, active: false), write(.fireplace, 180, active: false), write(.fireplace, 179, active: false),
                      write(.fireplace, 177, active: true), write(.fireplace, 177, target: 20, plan: 20)]
        let found = try await events(writes: writes, range: .week)
        let areas = found.filter(\.hasDuration)
        #expect(areas.count == 1)
        #expect(areas[0].source == .fireplace)
        #expect(areas[0].title == "Kamin an")
        #expect(areas[0].start == ago(270))
        #expect(areas[0].end == ago(177))
    }

    @Test("without a contact a window off write without a following on stays open")
    func windowWritesOpen() async throws {
        let found = try await events(writes: [write(.window, 30, active: false)])
        #expect(found.count == 1)
        #expect(found[0].source == .window)
        #expect(found[0].start == ago(30))
        #expect(found[0].end == nil)
    }

    @Test("a failed on write does not close the interval, a failed off write does not open one")
    func failedWritesIgnored() async throws {
        var failedOn = write(.fireplace, 20, active: true).command
        failedOn.status = .failed
        var failedOff = write(.fireplace, 90, active: false).command
        failedOff.status = .failed
        let journal = InMemoryJournalStore(commands: [failedOff, write(.fireplace, 60, active: false).command, failedOn])
        let builder = HeatingRoomDetailBuilder(storage: MockStorageRepository(items: []), journal: journal, now: { now })
        let found = try await builder.detail(for: sources(), range: .day).events
        #expect(found.count == 1)
        #expect(found[0].start == ago(60))
        #expect(found[0].end == nil)
    }

    @Test("a system on write after a fireplace off write closes the interval")
    func systemWriteCloses() async throws {
        let found = try await events(writes: [write(.fireplace, 60, active: false), write(.system, 20, active: true)])
        let areas = found.filter(\.hasDuration)
        #expect(areas.count == 1)
        #expect(areas[0].start == ago(60))
        #expect(areas[0].end == ago(20))
    }

    @Test("a target write alone after the fireplace is on again makes no event")
    func onWithoutOff() async throws {
        #expect(try await events(writes: [write(.fireplace, 30, active: true), write(.fireplace, 30, target: 20, plan: 20)]).isEmpty)
    }

    @Test("a target that differs from the value the server wrote last is an observed event")
    func observed() async throws {
        let items = [EntityStorageItem(key: target, timestamp: ago(59), targetTemperatureInC: 21),
                     EntityStorageItem(key: target, timestamp: ago(30), targetTemperatureInC: 24)]
        let found = try await events(items, writes: [write(.plan, 60, target: 21, plan: 21)])
        let observed = found.filter { $0.source == .observed }
        #expect(observed.count == 1)
        #expect(observed[0].start == ago(30))
        #expect(observed[0].reason.contains("24"))
    }

    @Test("the echo of the server's own write is not observed, and neither is a change before any write")
    func notObserved() async throws {
        let echo = [EntityStorageItem(key: target, timestamp: ago(60).addingTimeInterval(2), targetTemperatureInC: 21)]
        #expect(try await events(echo, writes: [write(.plan, 60, target: 21, plan: 21)]).allSatisfy { $0.source != .observed })
        let before = [EntityStorageItem(key: target, timestamp: ago(30), targetTemperatureInC: 24)]
        #expect(try await events(before).isEmpty)
    }

    @Test("a new server write ends the observation: the same manual value is reported once")
    func observedOnce() async throws {
        let items = [EntityStorageItem(key: target, timestamp: ago(30), targetTemperatureInC: 24),
                     EntityStorageItem(key: target, timestamp: ago(20), targetTemperatureInC: 24)]
        let found = try await events(items, writes: [write(.plan, 60, target: 21, plan: 21)])
        #expect(found.filter { $0.source == .observed }.count == 1)
    }

    @Test("an event that began before the range keeps its real start and its pin sits at the range start")
    func clipping() async throws {
        let items = [EntityStorageItem(key: fireplace, timestamp: ago(300), isFireplaceOn: true),
                     EntityStorageItem(key: fireplace, timestamp: ago(60), isFireplaceOn: false)]
        let found = try await events(items, contacts: [fireplaceContact], range: .twoHours)
        #expect(found.count == 1)
        #expect(found[0].start == ago(300))
        #expect(found[0].pin == ago(120))
        #expect(found[0].end == ago(60))
    }

    @Test("events entirely outside the range are dropped, those inside pin at their start")
    func outside() async throws {
        let found = try await events(writes: [write(.plan, 500, target: 21, plan: 21), write(.plan, 30, target: 19, plan: 19)], range: .twoHours)
        #expect(found.count == 1)
        #expect(found[0].pin == found[0].start)
    }

    @Test("events are sorted by pin position")
    func sorted() async throws {
        let found = try await events(writes: [write(.plan, 10, target: 19, plan: 19), write(.system, 50, target: 20)])
        #expect(found.map(\.source) == [.system, .plan])
    }

    @Test("the writes the events look at reach back at most a day before the range, however old the state before it is")
    func writeLookback() async throws {
        let journal = StartSpyJournal(seededJournal())
        let items = [EntityStorageItem(key: window, timestamp: ago(60 * 24 * 90), isContactOpen: false)]   // a quiet contact, last changed months ago
        let builder = HeatingRoomDetailBuilder(storage: MockStorageRepository(items: items), journal: journal, now: { now })

        _ = try await builder.detail(for: sources(contacts: [windowContact]), range: .day)

        #expect(await journal.requestedStarts == [now.addingTimeInterval(-HeatingRange.day.duration - 24 * 3_600)])
    }

    @Test("without events the detail skips the contacts and the journal")
    func withoutEvents() async throws {
        let journal = StartSpyJournal(seededJournal())
        let items = [EntityStorageItem(key: window, timestamp: ago(200), isContactOpen: true)]
        let builder = HeatingRoomDetailBuilder(storage: MockStorageRepository(items: items), journal: journal, now: { now })

        let detail = try await builder.detail(for: sources(contacts: [windowContact]), range: .day, includeEvents: false)

        #expect(detail.events.isEmpty)
        #expect(await journal.requestedStarts.isEmpty)
    }
}
