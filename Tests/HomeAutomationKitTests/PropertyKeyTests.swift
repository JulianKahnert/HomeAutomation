//
//  PropertyKeyTests.swift
//  HomeAutomationKitTests
//

import Foundation
@testable import HAModels
import Testing

struct PropertyKeyTests {
    private let function = FunctionID()
    private let room = RoomID()
    private let home = HomeID()

    @Test func aKeyIsItsLevelPlusItsType() {
        let key = PropertyKey(function: function, type: .motionSensor)
        #expect(key.owner == .function(function))
        #expect(key.function == function)
        #expect(key == PropertyKey(owner: .function(function), type: .motionSensor))
        #expect(key != PropertyKey(function: function, type: .contactSensor))
        #expect(key != PropertyKey(function: FunctionID(), type: .motionSensor))
        #expect(PropertyKey(room: room, type: .motionSensor).function == nil)
    }

    @Test func idTypesNeverPassForEachOther() {
        let raw = UUID()
        #expect(PropertyOwner.function(FunctionID(raw)) != PropertyOwner.room(RoomID(raw)))
        #expect(PropertyOwner.room(RoomID(raw)) != PropertyOwner.home(HomeID(raw)))
        #expect(PropertyOwner.home(HomeID(raw)).level == .home)
        #expect(PropertyOwner.home(HomeID(raw)).rawID == raw)
    }

    @Test func aKeyRoundTripsThroughJSON() throws {
        for owner in [PropertyOwner.function(function), .room(room), .home(home)] {
            let key = PropertyKey(owner: owner, type: .temperatureSensor)
            let decoded = try JSONDecoder().decode(PropertyKey.self, from: JSONEncoder().encode(key))
            #expect(decoded == key)
        }
        let id = try JSONDecoder().decode(FunctionID.self, from: JSONEncoder().encode(function))
        #expect(id == function)
    }

    @Test func theNameOfAMeasuringPointIsPartOfTheIdentity() throws {
        let flow = PropertyKey(room: room, type: .genericTemperature, name: "Vorlauf")
        let back = PropertyKey(room: room, type: .genericTemperature, name: "Rücklauf")
        #expect(flow != back)
        #expect(flow != PropertyKey(room: room, type: .genericTemperature))
        #expect(Set([flow, back, PropertyKey(room: room, type: .genericTemperature, name: "Vorlauf")]).count == 2)
        #expect(flow.name == "Vorlauf")
        #expect(PropertyKey(room: room, type: .genericTemperature).name == nil)
        #expect(flow.description.contains("Vorlauf"))
        #expect(PropertyKey(room: room, type: .temperatureSensor).description == "room:\(room.raw.uuidString)/temperatureSensor")
        let decoded = try JSONDecoder().decode(PropertyKey.self, from: JSONEncoder().encode(flow))
        #expect(decoded == flow)
        #expect(decoded.name == "Vorlauf")
    }

    @Test func aPayloadWithoutANameIsReadWithoutOne() throws {
        let json = #"{"owner":{"level":"home","id":"\#(home.raw.uuidString)"},"type":"temperatureSensor"}"#
        let key = try JSONDecoder().decode(PropertyKey.self, from: Data(json.utf8))
        #expect(key == PropertyKey(home: home, type: .temperatureSensor))
        #expect(key.name == nil)
        let encoded = try #require(String(bytes: JSONEncoder().encode(key), encoding: .utf8))
        #expect(!encoded.contains("name"))
    }

    @Test func aReadingRoundTripsThroughJSON() throws {
        let reading = Reading(key: PropertyKey(function: function, type: .motionSensor),
                              place: Place(home: "Zuhause", room: "Bad", device: "Eve Motion", function: "Motion"),
                              value: .bool(true),
                              timestamp: Date(timeIntervalSince1970: 1_800_000_000),
                              origin: .homekit)
        let decoded = try JSONDecoder().decode(Reading.self, from: JSONEncoder().encode(reading))
        #expect(decoded == reading)
    }
}

struct QueryMatchesReadingTests {
    private let key = PropertyKey(function: FunctionID(), type: .motionSensor)
    private let bath = Place(home: "Zuhause", room: "Bad", device: "Eve Motion", function: "Motion")

    private func reading(_ place: Place, type: CharacteristicsType = .motionSensor) -> Reading {
        Reading(key: PropertyKey(function: key.function ?? FunctionID(), type: type), place: place, value: .bool(true))
    }

    @Test func aQueryFitsByHomeRoomAndKind() {
        #expect(FunctionQuery(home: "Zuhause", room: "Bad", kind: .motionSensor).matches(reading(bath)))
        #expect(!FunctionQuery(home: "Zuhause", room: "Bad", kind: .contactSensor).matches(reading(bath)))
        #expect(!FunctionQuery(home: "Zuhause", room: "Küche", kind: .motionSensor).matches(reading(bath)))
        #expect(!FunctionQuery(home: "Anderes Haus", room: "Bad", kind: .motionSensor).matches(reading(bath)))
    }

    @Test func deviceAndFunctionNarrowTheQuery() {
        #expect(FunctionQuery(home: "Zuhause", room: "Bad", kind: .motionSensor, device: "Eve Motion").matches(reading(bath)))
        #expect(!FunctionQuery(home: "Zuhause", room: "Bad", kind: .motionSensor, device: "Anderes").matches(reading(bath)))
        #expect(FunctionQuery(home: "Zuhause", room: "Bad", kind: .motionSensor, function: "Motion").matches(reading(bath)))
        #expect(!FunctionQuery(home: "Zuhause", room: "Bad", kind: .motionSensor, function: "Light").matches(reading(bath)))
    }

    /// The hard rule (ADR-011): a device that moved reports from where it stands now, never from its old room.
    @Test func aMovedDeviceNeverFitsTheQueryOfItsOldRoom() {
        let moved = Place(home: "Zuhause", room: "Küche", device: "Eve Motion", function: "Motion")
        let oldRoom = FunctionQuery(home: "Zuhause", room: "Bad", kind: .motionSensor)
        let newRoom = FunctionQuery(home: "Zuhause", room: "Küche", kind: .motionSensor)
        #expect(!oldRoom.matches(reading(moved)))
        #expect(newRoom.matches(reading(moved)))
    }

    @Test func aPropertyOfAHomeHasNoRoomAndFitsNoRoomQuery() {
        let homeLevel = Place(home: "Zuhause")
        #expect(!FunctionQuery(home: "Zuhause", room: "Bad", kind: .motionSensor).matches(reading(homeLevel)))
    }

    /// A value that hangs on a home answers a query by home: the room of the query does not apply to it.
    @Test func aHomeLevelPriceFitsTheQueryOfItsHome() {
        let price = Reading(key: PropertyKey(home: HomeID(), type: .energyPrice), place: Place(home: "Zuhause"), value: .number(0.2), origin: .server)
        #expect(FunctionQuery(home: "Zuhause", room: "Bad", kind: .energyPrice).matches(price))
        #expect(!FunctionQuery(home: "Anderes Haus", room: "Bad", kind: .energyPrice).matches(price))
        // a room-level value (the fireplace) still needs its room
        let fireplace = Reading(key: PropertyKey(room: RoomID(), type: .fireplaceState), place: Place(home: "Zuhause", room: "Wohnzimmer"), value: .bool(true), origin: .server)
        #expect(FunctionQuery(home: "Zuhause", room: "Wohnzimmer", kind: .fireplaceState).matches(fireplace))
        #expect(!FunctionQuery(home: "Zuhause", room: "Bad", kind: .fireplaceState).matches(fireplace))
    }

    @Test func theDirectoryResolvesAHomeLevelQueryToTheHome() async {
        let home = LevelDirectory.Home(id: HomeID(), name: "Zuhause")
        let directory = StaticFunctionDirectory([], levels: LevelDirectory(homes: [home], rooms: []))
        let keys = await directory.keys(matching: FunctionQuery(home: "Zuhause", room: "Bad", kind: .energyPrice))
        #expect(keys == [PropertyKey(home: home.id, type: .energyPrice)])
    }

    /// Matching is synchronous and pure: no actor hop, so it never waits behind other work.
    @Test(.timeLimit(.minutes(1))) func tenThousandReadingsAgainstARealisticConfigRunInMilliseconds() {
        let rooms = (0..<30).map { RoomName("Raum \($0)") }
        let kinds: [CharacteristicsType] = [.motionSensor, .contactSensor, .lightSensor, .temperatureSensor, .switcher, .batterySensor]
        let queries = rooms.flatMap { room in kinds.map { FunctionQuery(home: "Zuhause", room: room, kind: $0, device: DeviceName("Gerät \(room.name)")) } }
        #expect(queries.count >= 150)
        let readings = (0..<10_000).map { index -> Reading in
            let room = rooms[index % rooms.count]
            return Reading(key: PropertyKey(function: FunctionID(), type: kinds[index % kinds.count]),
                           place: Place(home: "Zuhause", room: room, device: DeviceName("Gerät \(room.name)"), function: nil),
                            value: .bool(true))
        }
        let clock = ContinuousClock()
        var hits = 0
        let elapsed = clock.measure {
            for reading in readings where queries.contains(where: { $0.matches(reading) }) { hits += 1 }
        }
        #expect(hits == readings.count)
        // Measured: 8 to 9 ms optimized (one run in twelve 17 ms), about 60 ms unoptimized (swift test). The budgets leave margin.
        // Shared CI runners are slower (about 260 ms unoptimized seen), so there the budget only guards against a complexity blow-up.
        // `swift test -c release` crashes the compiler on the ServerTests target (SIL linker, witness table of BridgedAdapter);
        // run it with a Package.swift without that target and `-Xswiftc -enable-testing --filter PropertyKeyTests`.
        #if DEBUG
        let budget = ProcessInfo.processInfo.environment["CI"] == nil ? Duration.milliseconds(100) : Duration.seconds(2)
        #else
        let budget = Duration.milliseconds(50)
        #endif
        #expect(elapsed < budget, "10,000 readings x \(queries.count) queries took \(elapsed)")
    }
}
