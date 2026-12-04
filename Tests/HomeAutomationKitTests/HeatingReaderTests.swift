//
//  HeatingReaderTests.swift
//  HomeAutomationKit
//

import Foundation
import HAApplicationLayer
import HAModels
import Synchronization
import Testing

/// A history source of memory that remembers what the builders asked for.
final class RecordingHistory: HeatingHistoryReading {
    private let inner: any HeatingHistoryReading
    private let calls = Mutex<[(keys: Set<PropertyKey>, start: Date, end: Date)]>([])

    init(_ items: [EntityStorageItem]) {
        inner = StorageHistoryReader(storage: MockStorageRepository(items: items))
    }

    var recorded: [(keys: Set<PropertyKey>, start: Date, end: Date)] { calls.withLock { $0 } }

    func history(of keys: [PropertyKey], start: Date, end: Date) async throws -> [PropertyKey: HeatingHistorySeries] {
        calls.withLock { $0.append((Set(keys), start, end)) }
        return try await inner.history(of: keys, start: start, end: end)
    }
}

/// The journal of memory that remembers what the builders asked for.
final class RecordingCommands: HeatingCommandReading {
    private let journal: InMemoryJournalStore
    private let calls = Mutex<[(functions: Set<FunctionID>, start: Date, end: Date)]>([])

    init(_ writes: [HeatingFixture]) {
        journal = seededJournal(writes)
    }

    var recorded: [(functions: Set<FunctionID>, start: Date, end: Date)] { calls.withLock { $0 } }

    func heatingWrites(functions: Set<FunctionID>, start: Date, end: Date) async throws -> [ActionLogItem] {
        calls.withLock { $0.append((functions, start, end)) }
        return try await JournalCommandReader(journal: journal).heatingWrites(functions: functions, start: start, end: end)
    }
}

@Suite("Heating builders over narrow readers")
struct HeatingReaderTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func id(_ place: String, _ name: String, _ type: CharacteristicsType) -> PropertyKey {
        testKey(placeId: place, name: name, characteristicsName: nil, characteristic: type)
    }

    private func room(_ place: String, timeZone: TimeZone = HeatingRoomSources.defaultTimeZone, contacts: Bool = false) -> HeatingRoomSources {
        HeatingRoomSources(roomID: TestIDs.shared.roomID(home: testHome, room: RoomName(place)),
                           name: place,
                           radiators: [.init(name: "Thermo",
                                             temperatureKey: id(place, "Thermo", .temperatureSensor),
                                             valvePositionKey: id(place, "Thermo", .valvePosition),
                                             targetTemperatureKey: id(place, "Thermo", .targetTemperature),
                                             functions: [id(place, "Thermo", .heating).function.unwrapped])],
                           roomSensors: [.init(name: "Sensor", key: id(place, "Sensor", .temperatureSensor))],
                           timeZone: timeZone,
                           plan: nil,
                           contacts: contacts ? [.init(source: .window, name: "Fenster", key: id(place, "Fenster", .contactSensor))] : [])
    }

    private func temp(_ key: PropertyKey, _ celsius: Double, minutesAgo: Double = 10) -> EntityStorageItem {
        EntityStorageItem(key: key, timestamp: now.addingTimeInterval(-minutesAgo * 60), temperatureInC: .init(value: celsius, unit: .celsius))
    }

    @Test("the overview asks for the keys of all rooms in one history read and reads no commands")
    func overviewIsOneRead() async throws {
        let rooms = ["Bad", "Küche", "Flur"].map { room($0) }
        let history = RecordingHistory(rooms.map { temp($0.radiators[0].temperatureKey, 20) })
        let commands = RecordingCommands([])

        let overview = try await HeatingOverviewBuilder(detail: HeatingRoomDetailBuilder(history: history, commands: commands, now: { now })).overview(for: rooms)

        #expect(overview.rooms.count == 3)
        #expect(history.recorded.count == 1)
        // thermostat temperature and valve, room sensor and plan target per room
        #expect(history.recorded[0].keys.count == 3 * 4)
        #expect(history.recorded[0].end > now, "the end covers a report of this very second")
        #expect(history.recorded[0].start == now.addingTimeInterval(-HeatingRange.week.duration))
        #expect(commands.recorded.isEmpty)
    }

    @Test("a room detail with events asks for contacts and radiator targets too, in one history read and one command read")
    func detailIsOneReadPerSource() async throws {
        let bad = room("Bad", contacts: true)
        let history = RecordingHistory([temp(bad.radiators[0].temperatureKey, 20)])
        let commands = RecordingCommands([])

        _ = try await HeatingRoomDetailBuilder(history: history, commands: commands, now: { now }).detail(for: bad, range: .day)

        #expect(history.recorded.count == 1)
        #expect(history.recorded[0].keys.count == 4 + 2)
        #expect(history.recorded[0].keys.contains(bad.contacts[0].key))
        #expect(history.recorded[0].keys.contains(bad.radiators[0].targetTemperatureKey.unwrapped))
        #expect(commands.recorded.count == 1)
        #expect(commands.recorded[0].functions == bad.journalFunctions)
        #expect(commands.recorded[0].start == now.addingTimeInterval(-HeatingRange.day.duration))
    }

    @Test("the journal reader reaches back a day before the range")
    func commandLookback() async throws {
        let radiator = id("Bad", "Thermo", .targetTemperature)
        let early = HeatingFixture(timestamp: now.addingTimeInterval(-3_600 * 20), action: .setTargetTemperature(radiator, celsius: 19), reason: .window)
        let tooEarly = HeatingFixture(timestamp: now.addingTimeInterval(-3_600 * 40), action: .setTargetTemperature(radiator, celsius: 18), reason: .window)
        let reader = JournalCommandReader(journal: seededJournal([early, tooEarly]))

        let writes = try await reader.heatingWrites(functions: [radiator.function.unwrapped], start: now.addingTimeInterval(-3_600 * 2), end: now)

        #expect(writes.map(\.value) == [19])
    }

    @Test("the days of the heatmap follow the time zone of the room's home")
    func timeZoneOfTheHome() async throws {
        // 22:00 UTC is 23:00 in Berlin (segment 3) and 17:00 in New York (segment 2).
        let instant = Date(timeIntervalSince1970: Double(1_800_000_000 - 1_800_000_000 % 86_400) + 22 * 3_600)
        let berlin = room("Bad", timeZone: TimeZone(identifier: "Europe/Berlin").unwrapped)
        let newYork = room("Bad", timeZone: TimeZone(identifier: "America/New_York").unwrapped)
        let items = [temp(berlin.radiators[0].temperatureKey, 20, minutesAgo: 0)]
        func lastSegment(_ source: HeatingRoomSources) async throws -> Int? {
            let builder = HeatingRoomDetailBuilder(history: RecordingHistory(items), commands: RecordingCommands([]), now: { instant })
            return try await HeatingOverviewBuilder(detail: builder).overview(for: [source]).heatmap.last?.segment
        }

        #expect(try await lastSegment(berlin) == 3)
        #expect(try await lastSegment(newYork) == 2)
    }

    @Test("the plan fallback follows the home's clock too")
    func planFallbackUsesTheRoomCalendar() async throws {
        var auckland = room("Bad", timeZone: TimeZone(identifier: "Pacific/Auckland").unwrapped)
        let allDays: [Time.Weekday] = [.sunday, .monday, .tuesday, .wednesday, .thursday, .friday, .saturday]
        auckland.plan = HeatingPlan([.init(weekdays: allDays, switchPoints: [.init(hour: 0, targetInC: 17), .init(hour: 12, targetInC: 21)])])
        let instant = Date(timeIntervalSince1970: Double(1_800_000_000 - 1_800_000_000 % 86_400))   // 00:00 UTC = 12:00 or 13:00 in Auckland
        let builder = HeatingRoomDetailBuilder(history: RecordingHistory([]), commands: RecordingCommands([]), now: { instant })

        let detail = try await builder.detail(for: auckland, range: .twoHours)

        #expect(detail.samples.last?.sollPlan == 21)
    }
}
