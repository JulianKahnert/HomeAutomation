//
//  HeatingRoomsEndpointTests.swift
//  HomeAutomationServer
//

import Foundation
import HAApplicationLayer
@testable import HAImplementations
@testable import HAModels
@testable import ServerKit
import StarActorSystem
import XCTVapor

/// `GET /heating/rooms` (the heating configuration resolved to keys) and `GET /journal/commands`.
final class HeatingRoomsEndpointTests: XCTestCase {
    var app: Application!
    private let token = "heating-rooms-token"
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private var journal = InMemoryJournalStore()

    private let weekdays: [Time.Weekday] = [.monday, .tuesday, .wednesday, .thursday, .friday]
    private var standardPlan: HeatingPlan {
        HeatingPlan([.init(weekdays: weekdays, switchPoints: [.init(hour: 22, targetInC: 17), .init(hour: 6, minute: 30, targetInC: 21)])])
    }

    private var room: RoomHeating {
        RoomHeating("Bad",
                    home: testHome,
                    room: "Bad - OG",
                    radiators: [Radiator(query: .init(room: "Bad - OG", device: "Thermo"))],
                    contacts: [.window(ContactSensorDevice(contactSensorQuery: FunctionQuery(home: testHome, room: "Bad - OG", kind: .contactSensor, device: "Fenster"), batterySensorQuery: nil))],
                    roomSensor: FunctionQuery(home: testHome, room: "Bad - OG", kind: .temperatureSensor, device: "Eve Room"),
                    displayName: "Bad Obergeschoss",
                    shortLabel: "Bad",
                    configuration: HeatingConfiguration(standardPlan: standardPlan))
    }

    override func setUp() async throws {
        app = try await Application.make(.testing)
        app.environment.arguments = ["serve"]
        app.authToken = token
        app.authDisabled = false
        let room = room
        app.configReader = StoredConfig(config: ConfigDTO(homes: [HomeLocation(home: testHome, location: Location(latitude: 1, longitude: 2), timeZone: "Europe/Lisbon")], automations: [AnyAutomation.create(from: room)]))
        app.storageReader = MemoryStorage()
        var directory = testDirectory(room)
        // the siblings of the radiator (its own temperature, valve and calibration) are other functions of the same device
        let siblings = try [CharacteristicsType.temperatureSensor, .valvePosition, .temperatureCalibration].map { type -> FunctionEntry in
            let key = testKey(placeId: "Bad - OG", name: "Thermo", characteristic: type)
            return FunctionEntry(key: key, place: try XCTUnwrap(key.testPlace))
        }
        directory = StaticFunctionDirectory(await directory.entries() + siblings, levels: await directory.levels())
        app.functionDirectory = directory
        app.journalReader = journal
        app.starActorSystem = StarActorSystem(name: "heating-rooms-tests")
        try routes(app)
    }

    override func tearDown() async throws {
        try await app.asyncShutdown()
        app = nil
    }

    private func get(_ path: String, headers: [String: String] = [:], token: String? = nil) async throws -> (HTTPStatus, Any, HTTPHeaders) {
        var status: HTTPStatus = .internalServerError
        var responseHeaders = HTTPHeaders()
        var data = Data()
        try await app.test(.GET,
                           path,
                           beforeRequest: { req in
            if let token { req.headers.add(name: .authorization, value: "Bearer \(token)") }
            for (name, value) in headers { req.headers.add(name: name, value: value) }
        }, afterResponse: { res async in
            status = res.status
            responseHeaders = res.headers
            data = Data(res.body.readableBytesView)
        })
        return (status, (try? JSONSerialization.jsonObject(with: data)) ?? NSNull(), responseHeaders)
    }

    // MARK: - Rooms

    func testTheRoomIsResolvedToKeysWithItsPlanAndTimeZone() async throws {
        let (status, json, _) = try await get("/heating/rooms", token: token)
        XCTAssertEqual(status, .ok)
        let rooms = try XCTUnwrap(json as? [[String: Any]])
        let bad = try XCTUnwrap(rooms.first)
        XCTAssertEqual(rooms.count, 1)
        XCTAssertEqual(bad["roomId"] as? String, RoomID.test("Bad - OG").raw.uuidString)
        XCTAssertEqual(bad["name"] as? String, "Bad Obergeschoss")
        XCTAssertEqual(bad["shortName"] as? String, "Bad")
        XCTAssertEqual(bad["homeTimeZone"] as? String, "Europe/Lisbon")
        XCTAssertEqual(bad["followsFireplace"] as? Bool, false)
        XCTAssertEqual((bad["planTargetKey"] as? [String: Any])?["characteristicType"] as? String, "targetTemperature")
        XCTAssertEqual((bad["planTargetKey"] as? [String: Any])?["level"] as? String, "room")

        // the room has no plan of its own: the standard plan is applied
        let schedule = try XCTUnwrap((bad["plan"] as? [[String: Any]])?.first)
        XCTAssertEqual(schedule["weekdays"] as? [String], ["monday", "tuesday", "wednesday", "thursday", "friday"])
        let points = try XCTUnwrap(schedule["switchPoints"] as? [[String: Any]])
        XCTAssertEqual(points.compactMap { $0["hour"] as? Int }, [6, 22], "sorted by time of day")
        XCTAssertEqual(points[0]["minute"] as? Int, 30)
        XCTAssertEqual(points[0]["targetInC"] as? Double, 21)

        let radiator = try XCTUnwrap((bad["radiators"] as? [[String: Any]])?.first)
        XCTAssertEqual(radiator["name"] as? String, "Thermo")
        func type(_ field: String) -> String? { (radiator[field] as? [String: Any])?["characteristicType"] as? String }
        XCTAssertEqual(type("temperatureKey"), "temperatureSensor")
        XCTAssertEqual(type("valvePositionKey"), "valvePosition")
        XCTAssertEqual(type("targetTemperatureKey"), "targetTemperature")
        XCTAssertFalse(try XCTUnwrap(radiator["functions"] as? [String]).isEmpty)
        XCTAssertEqual(Set(try XCTUnwrap(bad["journalFunctions"] as? [String])), Set(try XCTUnwrap(radiator["functions"] as? [String])))

        XCTAssertEqual((bad["roomSensors"] as? [[String: Any]])?.compactMap { $0["name"] as? String }, ["Eve Room"])
        let contact = try XCTUnwrap((bad["contacts"] as? [[String: Any]])?.first)
        XCTAssertEqual(contact["kind"] as? String, "window")
        XCTAssertEqual(contact["name"] as? String, "Fenster")
    }

    func testTheAnswerHasAWeakETagAndAnUnchangedOneAnswers304() async throws {
        let (_, _, headers) = try await get("/heating/rooms", token: token)
        let etag = try XCTUnwrap(headers.first(name: .eTag))
        XCTAssertTrue(etag.hasPrefix("W/\"") && etag.hasSuffix("\""), etag)
        let (again, _, sameHeaders) = try await get("/heating/rooms", headers: ["If-None-Match": etag], token: token)
        XCTAssertEqual(again, .notModified)
        XCTAssertEqual(sameHeaders.first(name: "X-API-Version"), "2")
        let (changed, _, _) = try await get("/heating/rooms", headers: ["If-None-Match": "W/\"other\""], token: token)
        XCTAssertEqual(changed, .ok)
    }

    func testARoomTheDirectoryDoesNotKnowIsLeftOut() async throws {
        app.functionDirectory = StaticFunctionDirectory([], levels: LevelDirectory())
        let (status, json, _) = try await get("/heating/rooms", token: token)
        XCTAssertEqual(status, .ok)
        XCTAssertEqual((json as? [Any])?.count, 0)
    }

    func testTheETagFollowsTheTimeZone() async throws {
        let (_, _, first) = try await get("/heating/rooms", token: token)
        app.configReader = StoredConfig(config: ConfigDTO(homes: [HomeLocation(home: testHome, location: Location(latitude: 1, longitude: 2))], automations: [AnyAutomation.create(from: room)]))
        let (_, json, second) = try await get("/heating/rooms", token: token)
        XCTAssertNotEqual(first.first(name: .eTag), second.first(name: .eTag))
        XCTAssertEqual((json as? [[String: Any]])?.first?["homeTimeZone"] as? String, "Europe/Berlin", "a home without a time zone is Europe/Berlin")
    }

    func testRoomsRequireAuthentication() async throws {
        let (status, _, _) = try await get("/heating/rooms")
        XCTAssertEqual(status, .unauthorized)
    }

    // MARK: - Journal commands

    private func seed(_ count: Int, function: PropertyKey, at offsets: [TimeInterval]? = nil) async throws {
        for index in 0..<count {
            let offset = offsets?[index] ?? Double(index)
            try await journal.addCommand(ActionLogItem(timestamp: base.addingTimeInterval(offset), action: .setTargetTemperature(function, celsius: 19 + Double(index)), reason: index.isMultiple(of: 2) ? .plan : .window))
        }
    }

    private func stamp(_ offset: TimeInterval) -> String {
        base.addingTimeInterval(offset).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    /// The range is required and ends now by default, and `base` lies ahead of now: a query without one gets a range round `base`.
    private func commands(_ query: String) async throws -> (HTTPStatus, [String: Any]) {
        var query = query
        if !query.contains("start=") { query += "&start=\(stamp(-1_000))" }
        if !query.contains("end=") { query += "&end=\(stamp(1_000))" }
        let (status, json, _) = try await get("/journal/commands?\(query)", token: token)
        return (status, (json as? [String: Any]) ?? [:])
    }

    func testCommandsOfTheGivenFunctionsAreListedOldestFirstWithReasonAsOpenString() async throws {
        let radiator = testKey(placeId: "Bad - OG", name: "Thermo", characteristic: .targetTemperature)
        let other = testKey(placeId: "Keller", name: "Thermo", characteristic: .targetTemperature)
        try await seed(3, function: radiator)
        try await seed(2, function: other)
        let function = try XCTUnwrap(radiator.function).raw.uuidString

        let (status, page) = try await commands("function=\(function)")
        XCTAssertEqual(status, .ok)
        let listed = try XCTUnwrap(page["commands"] as? [[String: Any]])
        XCTAssertEqual(listed.compactMap { $0["value"] as? Double }, [19, 20, 21])
        XCTAssertEqual(listed.compactMap { $0["reason"] as? String }, ["plan", "window", "plan"])
        XCTAssertEqual(listed.first?["status"] as? String, "executed")
        XCTAssertEqual((listed.first?["key"] as? [String: Any])?["id"] as? String, function)
        XCTAssertNil(page["nextCursor"])
    }

    func testCommandsAreCutByStartAndEnd() async throws {
        let radiator = testKey(placeId: "Bad - OG", name: "Thermo", characteristic: .targetTemperature)
        try await seed(4, function: radiator, at: [0, 10, 20, 30])
        let function = try XCTUnwrap(radiator.function).raw.uuidString
        let start = base.addingTimeInterval(10).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let end = base.addingTimeInterval(30).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let (_, page) = try await commands("function=\(function)&start=\(start)&end=\(end)")
        XCTAssertEqual((page["commands"] as? [[String: Any]])?.compactMap { $0["value"] as? Double }, [20, 21], "start inclusive, end exclusive")
    }

    func testCommandsPageByCursorAndTiedTimestampsAreKept() async throws {
        let radiator = testKey(placeId: "Bad - OG", name: "Thermo", characteristic: .targetTemperature)
        try await seed(5, function: radiator, at: [0, 5, 5, 5, 9])
        let function = try XCTUnwrap(radiator.function).raw.uuidString
        var seen: [Double] = []
        var cursor: String?
        var pages = 0
        repeat {
            let (status, page) = try await commands("function=\(function)&limit=2" + (cursor.map { "&cursor=\($0)" } ?? ""))
            XCTAssertEqual(status, .ok)
            seen += (page["commands"] as? [[String: Any]])?.compactMap { $0["value"] as? Double } ?? []
            cursor = page["nextCursor"] as? String
            pages += 1
        } while cursor != nil && pages < 10
        XCTAssertEqual(Set(seen), [19, 20, 21, 22, 23])
        XCTAssertEqual(seen.count, 5, "no command twice")
        XCTAssertEqual(pages, 3)
    }

    func testCommandsLimitIsClampedAndBadParametersAre400() async throws {
        let radiator = testKey(placeId: "Bad - OG", name: "Thermo", characteristic: .targetTemperature)
        try await seed(3, function: radiator)
        let function = try XCTUnwrap(radiator.function).raw.uuidString
        let (huge, page) = try await commands("function=\(function)&limit=2000000000")
        XCTAssertEqual(huge, .ok)
        XCTAssertEqual((page["commands"] as? [Any])?.count, 3)
        let (zero, one) = try await commands("function=\(function)&limit=0")
        XCTAssertEqual(zero, .ok)
        XCTAssertEqual((one["commands"] as? [Any])?.count, 1)
        let (badFunction, problem) = try await commands("function=nope")
        XCTAssertEqual(badFunction, .badRequest)
        XCTAssertNotNil(problem["title"] as? String)
        let (badCursor, _) = try await commands("function=\(function)&cursor=garbage")
        XCTAssertEqual(badCursor, .badRequest)
        let (none, empty) = try await commands("limit=5")
        XCTAssertEqual(none, .ok)
        XCTAssertEqual((empty["commands"] as? [Any])?.count, 0, "without a function the answer is empty")
    }

    func testTheRangeIsRequiredAndAtMost366Days() async throws {
        let radiator = testKey(placeId: "Bad - OG", name: "Thermo", characteristic: .targetTemperature)
        let function = try XCTUnwrap(radiator.function).raw.uuidString
        let (noStart, _, _) = try await get("/journal/commands?function=\(function)", token: token)
        XCTAssertEqual(noStart, .badRequest, "a required parameter is missing")
        let (tooLong, long) = try await commands("function=\(function)&start=\(stamp(0))&end=\(stamp(367 * 86_400))")
        XCTAssertEqual(tooLong, .badRequest)
        XCTAssertEqual(long["type"] as? String, "rangeTooLong")
        let (reversed, _) = try await commands("function=\(function)&start=\(stamp(10))&end=\(stamp(0))")
        XCTAssertEqual(reversed, .badRequest)
        let (exact, _) = try await commands("function=\(function)&start=\(stamp(0))&end=\(stamp(366 * 86_400))")
        XCTAssertEqual(exact, .ok)
    }

    func testCommandsRequireAuthentication() async throws {
        let (status, _, _) = try await get("/journal/commands")
        XCTAssertEqual(status, .unauthorized)
    }
}
