//
//  TestSupport.swift
//  ServerTests
//
//  A copy of the helpers of HomeAutomationKitTests/QueryTestSupport.swift: this target cannot import them.
//
import Foundation
@testable import HAModels

/// The home of the tests; a test with two homes names its own.
let testHome: HomeName = "Zuhause"

extension DeviceQuery {
    /// A device of the test home.
    init(room: RoomName, device: DeviceName? = nil, function: FunctionName? = nil) {
        self.init(home: testHome, room: room, device: device, function: function)
    }
}

/// The ids of a test: derived from the names, so the same place has the same id in every test and run. The place of each id
/// is remembered, so a test hands out events and readings without a directory (`HomeEvent.change(entity:)`).
final class TestIDs: @unchecked Sendable {
    static let shared = TestIDs()
    private let lock = NSLock()
    private var places: [PropertyOwner: Place] = [:]

    private static func uuid(_ text: String) -> UUID {
        // two FNV-1a runs over the text: stable across runs, unlike `hashValue`
        func fnv(_ text: String, seed: UInt64) -> UInt64 {
            var hash = seed
            for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
            return hash
        }
        let high = fnv(text, seed: 0xcbf29ce484222325)
        let low = fnv(text, seed: 0x84222325cbf29ce4)
        return UUID(uuid: (UInt8(truncatingIfNeeded: high >> 56), UInt8(truncatingIfNeeded: high >> 48), UInt8(truncatingIfNeeded: high >> 40), UInt8(truncatingIfNeeded: high >> 32),
                           UInt8(truncatingIfNeeded: high >> 24), UInt8(truncatingIfNeeded: high >> 16), UInt8(truncatingIfNeeded: high >> 8), UInt8(truncatingIfNeeded: high),
                           UInt8(truncatingIfNeeded: low >> 56), UInt8(truncatingIfNeeded: low >> 48), UInt8(truncatingIfNeeded: low >> 40), UInt8(truncatingIfNeeded: low >> 32),
                           UInt8(truncatingIfNeeded: low >> 24), UInt8(truncatingIfNeeded: low >> 16), UInt8(truncatingIfNeeded: low >> 8), UInt8(truncatingIfNeeded: low)))
    }

    private func remember(_ owner: PropertyOwner, _ place: Place) {
        lock.lock()
        places[owner] = place
        lock.unlock()
    }

    func place(of owner: PropertyOwner) -> Place? {
        lock.lock()
        defer { lock.unlock() }
        return places[owner]
    }

    /// Every home and room a test has named so far.
    func levels() -> LevelDirectory {
        lock.lock()
        defer { lock.unlock() }
        var homes: [LevelDirectory.Home] = []
        var rooms: [LevelDirectory.Room] = []
        for (owner, place) in places {
            switch owner {
            case .home(let id): homes.append(.init(id: id, name: place.home))
            case .room(let id):
                if let name = place.room { rooms.append(.init(id: id, home: HomeID(Self.uuid("home|\(place.home.name)")), name: name)) }
            case .function: break
            }
        }
        return LevelDirectory(homes: homes, rooms: rooms)
    }

    func homeID(_ home: HomeName) -> HomeID {
        let id = HomeID(Self.uuid("home|\(home.name)"))
        remember(.home(id), Place(home: home))
        return id
    }

    func roomID(home: HomeName, room: RoomName) -> RoomID {
        let id = RoomID(Self.uuid("room|\(home.name)|\(room.name)"))
        remember(.room(id), Place(home: home, room: room))
        return id
    }

    func functionID(at place: Place) -> FunctionID {
        let id = FunctionID(Self.uuid("function|\(place.home.name)|\(place.room?.name ?? "")|\(place.device ?? "")|\(place.function ?? "")"))
        remember(.function(id), place)
        return id
    }
}

extension FunctionQuery {
    /// Where a function that answers exactly this query stands.
    var testPlace: Place {
        Place(home: home, room: room, device: device ?? "", function: function)
    }

    /// The key a value of exactly this function is stored under in a test: the function of this place, or, for a value the
    /// server owns, the room (the mock's directory maps it back).
    var testKey: PropertyKey {
        testKey(of: kind)
    }

    func testKey(of kind: CharacteristicsType) -> PropertyKey {
        switch kind.serverOwnedLevel {
        case .home: return PropertyKey(home: TestIDs.shared.homeID(home), type: kind)
        case .room: return PropertyKey(room: TestIDs.shared.roomID(home: home, room: room), type: kind)
        case .function, nil: break
        }
        return PropertyKey(function: TestIDs.shared.functionID(at: testPlace), type: kind)
    }
}

/// The key of a property at a place, as the old tests named an entity: the room, the device and the function.
func testKey(placeId: String, name: String, characteristicsName: String? = nil, characteristic: CharacteristicsType, home: HomeName = testHome) -> PropertyKey {
    FunctionQuery(home: home, room: RoomName(placeId), kind: characteristic, device: DeviceName(name), function: characteristicsName.map { FunctionName($0) }).testKey
}

extension PropertyKey {
    /// The place the test registered for this key: where its function stands, or the room or home of a server-owned value.
    var testPlace: Place? { TestIDs.shared.place(of: owner) }
}

extension HomeEvent {
    /// A change of an item a test made with `testKey`; its place is the one the key was made for.
    static func change(entity item: EntityStorageItem) -> HomeEvent {
        guard let place = item.key.testPlace else {
            preconditionFailure("The key \(item.key) was not made with a test helper, so it has no place")
        }
        return .change(Reading(item, place: place))
    }
}

extension Reading {
    /// The reading of an item a test made with `testKey`.
    init(_ item: EntityStorageItem) {
        guard let place = item.key.testPlace else { preconditionFailure("The key \(item.key) has no place") }
        self.init(item, place: place)
    }
}

extension EntityStorageItem {
    /// An item for the function a query names, for a test that feeds the mock.
    init?(query: FunctionQuery, value: Value, timestamp: Date = Date(), origin: Origin = .homekit) {
        self.init(key: query.testKey, timestamp: timestamp, value: value, origin: origin)
    }
}

/// A directory with one property for every query found in the given devices and automations.
func testDirectory(_ values: Any...) -> StaticFunctionDirectory {
    var entries: [FunctionEntry] = []
    for value in values {
        for query in FunctionQuery.all(in: value) where query.kind.serverOwnedLevel == nil && !entries.contains(where: { $0.key == query.testKey }) {
            entries.append(FunctionEntry(key: query.testKey, place: query.testPlace))
        }
    }
    return StaticFunctionDirectory(entries, levels: testLevels(values))
}

/// The homes and rooms the queries of the given devices and automations name.
func testLevels(_ values: [Any]) -> LevelDirectory {
    var homes: [LevelDirectory.Home] = []
    var rooms: [LevelDirectory.Room] = []
    for value in values {
        for query in FunctionQuery.all(in: value) {
            let homeID = TestIDs.shared.homeID(query.home)
            if !homes.contains(where: { $0.id == homeID }) { homes.append(.init(id: homeID, name: query.home)) }
            let roomID = TestIDs.shared.roomID(home: query.home, room: query.room)
            if !rooms.contains(where: { $0.id == roomID }) { rooms.append(.init(id: roomID, home: homeID, name: query.room)) }
        }
    }
    return LevelDirectory(homes: homes, rooms: rooms)
}

/// The electricity price of the test home (a value of the home).
var testElectricityPriceKey: PropertyKey { PropertyKey(home: TestIDs.shared.homeID(testHome), type: .energyPrice) }

extension PropertyKey {
    /// A property the server owns, for a test of the report path: a property of a room named after `name` (a value of a room is
    /// the server's, whatever its type).
    static func serverOwned(name: String, characteristic: CharacteristicsType) -> PropertyKey {
        PropertyKey(room: TestIDs.shared.roomID(home: testHome, room: RoomName(name)), type: characteristic)
    }
}

/// A directory that knows everything a test has named so far (every id handed out by `TestIDs`), for a test with a real
/// `HomeManager` that makes up its devices as it goes.
struct TestIDsDirectory: FunctionDirectory {
    func entries() async -> [FunctionEntry] { [] }
    func levels() async -> LevelDirectory { TestIDs.shared.levels() }
    func place(of key: PropertyKey) async -> Place? { TestIDs.shared.place(of: key.owner) }
}

/// The outdoor temperature of the test home (a value of the home).
var testOutdoorTemperatureKey: PropertyKey { PropertyKey(home: TestIDs.shared.homeID(testHome), type: .temperatureSensor) }

/// The plan target of a room of the test home (a value of the room).
func testPlanTargetKey(room: RoomName) -> PropertyKey { PropertyKey(room: TestIDs.shared.roomID(home: testHome, room: room), type: .targetTemperature) }

/// The homes and rooms of a directory of tests: every room of the given places, with its home.
func testLevels(rooms: [(home: HomeName, room: RoomName)]) -> LevelDirectory {
    var homes: [LevelDirectory.Home] = []
    var levelRooms: [LevelDirectory.Room] = []
    for (home, room) in rooms {
        let homeID = TestIDs.shared.homeID(home)
        if !homes.contains(where: { $0.id == homeID }) { homes.append(.init(id: homeID, name: home)) }
        let roomID = TestIDs.shared.roomID(home: home, room: room)
        if !levelRooms.contains(where: { $0.id == roomID }) { levelRooms.append(.init(id: roomID, home: homeID, name: room)) }
    }
    return LevelDirectory(homes: homes, rooms: levelRooms)
}

extension RoomID {
    /// The id the tests give the room.
    static func test(_ room: RoomName, home: HomeName = testHome) -> RoomID { TestIDs.shared.roomID(home: home, room: room) }
}

/// The text of a response body or encoder output, for assertions and failure messages.
func utf8Text(_ data: Data) -> String {
    String(data: data, encoding: .utf8) ?? "<not UTF-8: \(data.count) bytes>"
}
