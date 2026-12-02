//
//  AutomationQueriesTests.swift
//  HomeAutomationKit
//

import Foundation
import HAImplementations
import HAModels
import Testing

@Suite("Queries of automations")
struct AutomationQueriesTests {
    private let motion = EveMotion(query: .init(home: "Zuhause", room: "room1", device: "motion1"))

    @Test("the queries of an automation skip battery sensors and duplicates")
    func involvedQueriesSkipBatterySensorsAndDuplicates() throws {
        let automation = MotionAtNight("night", motionSensors: [motion], lightSensor: motion, lights: [], minBrightness: 0.1)

        let queries = automation.involvedQueries

        #expect(Set(queries.map(\.kind)) == [.motionSensor, .lightSensor])
        #expect(queries.count == 2)
        #expect(automation.getQueries().contains { $0.kind == .batterySensor })
    }

    @Test("the kind survives the stored configuration: the device class is gone after decoding, the query keeps its kind")
    func kindSurvivesEncoding() throws {
        let automation = MotionAtNight("night", motionSensors: [motion], lightSensor: motion, lights: [], minBrightness: 0.1)

        let data = try JSONEncoder().encode(AnyAutomation.create(from: automation))
        let decoded = try JSONDecoder().decode(AnyAutomation.self, from: data).automation

        #expect(Set(decoded.getQueries()) == Set(automation.getQueries()))
        #expect(decoded.getQueries().contains(motion.motionSensorQuery))
        #expect(decoded.getQueries().contains(motion.lightSensorQuery.unwrapped))
    }

    @Test("home, room and kind are mandatory, the names of device and function narrow")
    func matching() {
        let strip = Place(home: "Zuhause", room: "Büro", device: "Leiste Schreibtisch", function: "Dose 1")
        let anyStrip = FunctionQuery(home: "Zuhause", room: "Büro", kind: .switcher)

        #expect(anyStrip.matches(place: strip, type: .switcher))
        #expect(anyStrip.with(kind: .motionSensor).matches(place: strip, type: .switcher) == false)
        #expect(FunctionQuery(home: "Anderswo", room: "Büro", kind: .switcher).matches(place: strip, type: .switcher) == false)
        #expect(FunctionQuery(home: "Zuhause", room: "Flur", kind: .switcher).matches(place: strip, type: .switcher) == false)
        #expect(FunctionQuery(home: "Zuhause", room: "Büro", kind: .switcher, device: "Leiste Schreibtisch").matches(place: strip, type: .switcher))
        #expect(FunctionQuery(home: "Zuhause", room: "Büro", kind: .switcher, device: "Leiste Schreibtisch", function: "Dose 1").matches(place: strip, type: .switcher))
        #expect(FunctionQuery(home: "Zuhause", room: "Büro", kind: .switcher, device: "Leiste Schreibtisch", function: "Dose 2").matches(place: strip, type: .switcher) == false)
        #expect(FunctionQuery(home: "Zuhause", room: "Büro", kind: .switcher, device: "Andere Leiste").matches(place: strip, type: .switcher) == false)
    }

    @Test("a reading matches the query of the place it came from")
    func readingMatchesItsQuery() {
        let query = FunctionQuery(home: testHome, room: "Büro", kind: .switcher, device: "Leiste")
        let reading = Reading(EntityStorageItem(key: query.testKey, isDeviceOn: true))

        #expect(query.matches(reading))
        #expect(query.with(kind: .motionSensor).matches(reading) == false)
    }

    @Test("a reading of a device that moved to another room never matches a query of the old room")
    func movedDeviceNeverMatchesOldRoom() {
        let oldRoom = FunctionQuery(home: testHome, room: "Büro", kind: .switcher, device: "Leiste")
        let newRoom = FunctionQuery(home: testHome, room: "Flur", kind: .switcher, device: "Leiste")
        // the function keeps its key (and its history); only the place it reports from is the new one
        let item = EntityStorageItem(key: oldRoom.testKey, isDeviceOn: true)
        let reading = Reading(item, place: newRoom.testPlace)

        #expect(oldRoom.matches(reading) == false)
        #expect(newRoom.matches(reading))
    }

    @Test("10,000 readings against 30 queries are matched in well under a second")
    func matchingIsFast() {
        let rooms: [RoomName] = ["Büro", "Flur", "Küche", "Bad", "Keller", "Wohnzimmer"]
        let kinds: [CharacteristicsType] = [.switcher, .motionSensor, .temperatureSensor, .contactSensor, .lightSensor]
        let queries = rooms.flatMap { room in kinds.map { FunctionQuery(home: testHome, room: room, kind: $0, device: "Gerät") } }
        #expect(queries.count == 30)
        let readings = (0..<10_000).map { index -> Reading in
            let query = queries[index % queries.count]
            return Reading(key: query.testKey, place: query.testPlace, value: .bool(index.isMultiple(of: 2)))
        }

        var hits = 0
        let elapsed = ContinuousClock().measure {
            for reading in readings where queries.contains(where: { $0.matches(reading) }) { hits += 1 }
        }

        #expect(hits == readings.count)
        #expect(elapsed < .seconds(1))
    }
}
