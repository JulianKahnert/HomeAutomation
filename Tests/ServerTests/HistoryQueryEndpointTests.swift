//
//  HistoryQueryEndpointTests.swift
//  HomeAutomationServer
//

import Foundation
import HAApplicationLayer
@testable import HAImplementations
@testable import HAModels
@testable import ServerKit
import StarActorSystem
import XCTVapor

/// The stored changes per property, in memory; it pages like the database does: newest first, ties by row id.
struct MemoryHistoryStore: HistoryQueryStore {
    var changes: [PropertyKey: [PropertyChange]] = [:]
    var lastReports: [PropertyKey: Date] = [:]

    func historyPage(of key: PropertyKey, start: Date, end: Date, after cursor: HistoryCursor?, limit: Int, sampleSeconds: Int?, includePrevious: Bool) async throws -> StoredHistoryPage? {
        guard let all = changes[key] else { return nil }
        let newestFirst = all.sorted { ($0.timestamp, $0.id) > ($1.timestamp, $1.id) }
        let inRange = newestFirst.filter { $0.timestamp >= start && $0.timestamp < end }.page(after: cursor, sampleSeconds: sampleSeconds)
        let page = Array(inRange.prefix(limit))
        let hasMore = inRange.count > limit
        return StoredHistoryPage(changes: page,
                                 hasMore: hasMore,
                                 previous: includePrevious && !hasMore ? newestFirst.first { $0.timestamp < start } : nil,
                                 lastReport: cursor == nil ? lastReports[key] ?? newestFirst.first?.timestamp : nil)
    }
}

/// HTTP in, JSON out: the generic reads (`POST /history/query`, `GET /properties`, `GET /homes`) and the version header.
final class HistoryQueryEndpointTests: XCTestCase {
    var app: Application!
    private let token = "history-query-token"
    /// An hour ago: the default end of a query is now, and a range is 366 days at most.
    private let base = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 3_600).rounded())
    private let battery = PropertyKey(function: FunctionID(UUID()), type: .batterySensor)
    private let unknown = PropertyKey(function: FunctionID(UUID()), type: .batterySensor)

    private func change(_ id: Int, _ offset: TimeInterval, _ value: Double, origin: String = "homekit") -> PropertyChange {
        PropertyChange(id: id, timestamp: base.addingTimeInterval(offset), value: .number(value), origin: origin)
    }

    override func setUp() async throws {
        app = try await Application.make(.testing)
        app.environment.arguments = ["serve"]
        app.authToken = token
        app.authDisabled = false
        app.configReader = StoredConfig(config: ConfigDTO(homes: [HomeLocation(home: testHome, location: Location(latitude: 52.5, longitude: 13.4), timeZone: "America/New_York")], automations: []))
        app.starActorSystem = StarActorSystem(name: "history-tests")
        var store = MemoryHistoryStore()
        // 50 and 49 before the range, then four in it; three share one instant (ids 4, 5, 6 at +20).
        store.changes[battery] = [change(1, -200, 50), change(2, -100, 49), change(3, 10, 48), change(4, 20, 47), change(5, 20, 46), change(6, 20, 45), change(7, 30, 44)]
        store.lastReports[battery] = base.addingTimeInterval(90)
        app.historyStore = store
        app.functionDirectory = StaticFunctionDirectory([], levels: testLevels(rooms: [(testHome, "Bad")]))
        app.storageReader = MemoryStorage()
        try routes(app)
    }

    override func tearDown() async throws {
        try await app.asyncShutdown()
        app = nil
    }

    private func ref(_ key: PropertyKey) -> [String: Any] {
        ["level": key.owner.level.rawValue, "id": key.owner.rawID.uuidString, "characteristicType": key.type.rawValue]
    }

    private func date(_ offset: TimeInterval) -> String {
        base.addingTimeInterval(offset).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    private func send(_ method: HTTPMethod, _ path: String, body: [String: Any]? = nil, token: String? = nil) async throws -> (HTTPStatus, [String: Any], HTTPHeaders) {
        var status: HTTPStatus = .internalServerError
        var headers = HTTPHeaders()
        var data = Data()
        try await app.test(method,
                           path,
                           beforeRequest: { req in
            if let token { req.headers.add(name: .authorization, value: "Bearer \(token)") }
            if let body {
                req.headers.contentType = .json
                req.body = ByteBuffer(data: try JSONSerialization.data(withJSONObject: body))
            }
        }, afterResponse: { res async in
            status = res.status
            headers = res.headers
            data = Data(res.body.readableBytesView)
        })
        let json = (try? JSONSerialization.jsonObject(with: data)) ?? NSNull()
        return (status, (json as? [String: Any]) ?? ["array": json], headers)
    }

    private func query(_ body: [String: Any]) async throws -> (HTTPStatus, [String: Any]) {
        let (status, json, _) = try await send(.POST, "/history/query", body: body, token: token)
        return (status, json)
    }

    private func results(_ json: [String: Any]) throws -> [[String: Any]] {
        try XCTUnwrap(json["results"] as? [[String: Any]])
    }

    private func values(_ entries: Any?) -> [Int] {
        (entries as? [[String: Any]])?.compactMap { $0["n"] as? Int } ?? []
    }

    // MARK: - History query

    func testEachKeyGetsItsOwnStatusInRequestOrder() async throws {
        let bad: [String: Any] = ["level": "galaxy", "id": battery.owner.rawID.uuidString, "characteristicType": "batterySensor"]
        let notAnId: [String: Any] = ["level": "function", "id": "nope", "characteristicType": "batterySensor"]
        let strange: [String: Any] = ["level": "function", "id": UUID().uuidString, "characteristicType": "doesNotExist"]
        let (status, json) = try await query(["keys": [ref(battery), ref(unknown), bad, notAnId, strange], "start": date(0)])
        XCTAssertEqual(status, .ok)
        let found = try results(json)
        XCTAssertEqual(found.compactMap { $0["status"] as? String }, ["ok", "unknownKey", "invalidKey", "invalidKey", "unknownKey"])
        XCTAssertEqual((found[0]["key"] as? [String: Any])?["id"] as? String, battery.owner.rawID.uuidString)
        XCTAssertEqual(found[0]["valueKind"] as? String, "batterySensor")
        XCTAssertEqual((found[1]["entries"] as? [Any])?.count, 0)
    }

    func testEnergyPriceCarriesItsUnitSymbolAndAKindWithoutUnitCarriesNone() async throws {
        var store = app.historyStore as? MemoryHistoryStore ?? MemoryHistoryStore()
        store.changes[testElectricityPriceKey] = [change(10, 10, 0.31)]
        app.historyStore = store
        let (_, json) = try await query(["keys": [ref(testElectricityPriceKey), ref(battery)], "start": date(0)])
        let found = try results(json)
        XCTAssertEqual(found[0]["unit"] as? String, "€/kWh")
        XCTAssertEqual(found[1]["unit"] as? String, "%")
    }

    func testEntriesAreNewestFirstAndThePreviousStateComesWithIt() async throws {
        let (_, json) = try await query(["keys": [ref(battery)], "start": date(0), "end": date(25)])
        let result = try XCTUnwrap(results(json).first)
        // start inclusive, end exclusive: +10 and the three at +20; the tied ones newest row first.
        XCTAssertEqual(values(result["entries"]), [45, 46, 47, 48])
        XCTAssertEqual((result["previous"] as? [String: Any])?["n"] as? Int, 49)
        XCTAssertEqual(result["status"] as? String, "ok")
    }

    func testPreviousCanBeLeftOutAndOriginIsOptIn() async throws {
        let (_, json) = try await query(["keys": [ref(battery)], "start": date(0), "includePrevious": false])
        let plain = try XCTUnwrap(results(json).first)
        XCTAssertNil(plain["previous"])
        XCTAssertNil((plain["entries"] as? [[String: Any]])?.first?["o"])
        let (_, withOrigin) = try await query(["keys": [ref(battery)], "start": date(0), "includeOrigin": true])
        XCTAssertEqual(((try results(withOrigin).first)?["entries"] as? [[String: Any]])?.first?["o"] as? String, "homekit")
    }

    func testTimestampsCarryFractionalSeconds() async throws {
        var store = MemoryHistoryStore()
        store.changes[battery] = [PropertyChange(id: 1, timestamp: base.addingTimeInterval(0.25), value: .number(1), origin: "homekit")]
        app.historyStore = store
        let (_, json) = try await query(["keys": [ref(battery)], "start": date(-10), "end": date(10)])
        let stamp = try XCTUnwrap(((try results(json).first)?["entries"] as? [[String: Any]])?.first?["t"] as? String)
        XCTAssertTrue(stamp.hasSuffix(".250Z"), stamp)
    }

    func testTruncatedPagesContinueByCursorAndNeverSkipTiedTimestamps() async throws {
        var collected: [Int] = []
        var cursors: [[String: Any]] = []
        var pages = 0
        var previousSeen = 0
        while true {
            var body: [String: Any] = ["keys": [ref(battery)], "start": date(0), "limitPerKey": 2]
            if !cursors.isEmpty { body["cursors"] = cursors }
            let (status, json) = try await query(body)
            XCTAssertEqual(status, .ok)
            let result = try XCTUnwrap(results(json).first)
            collected += values(result["entries"])
            if result["previous"] != nil { previousSeen += 1 }
            pages += 1
            guard result["status"] as? String == "truncated" else {
                XCTAssertNil(result["nextCursor"])
                break
            }
            XCTAssertNil(result["previous"], "the previous state comes with the last page only")
            cursors = [["key": ref(battery), "cursor": try XCTUnwrap(result["nextCursor"] as? String)]]
            XCTAssertLessThan(pages, 10)
        }
        // newest first by timestamp, then by row id: 44 | 45, 46, 47 (one instant, the cut falls inside it) | 48
        XCTAssertEqual(collected, [44, 45, 46, 47, 48])
        XCTAssertEqual(pages, 3)
        XCTAssertEqual(previousSeen, 1)
    }

    func testCursorAnswersAreOpaqueAndAForeignOneIsInvalid() async throws {
        let (status, problem) = try await query(["keys": [ref(battery)], "start": date(0), "cursors": [["key": ref(battery), "cursor": "garbage"]]])
        XCTAssertEqual(status, .badRequest, "an unparsable cursor is a bad request, not a key status")
        XCTAssertEqual(problem["type"] as? String, "invalidCursor")
        XCTAssertNotNil(problem["detail"] as? String)
        let cursor = HistoryCursor(timestamp: base.addingTimeInterval(0.123456), id: 42)
        XCTAssertEqual(HistoryCursor(cursor.text), cursor)
        XCTAssertNil(HistoryCursor("not a cursor"))
    }

    func testAnEnvelopeThatIsTooBigOrReversedIsABadRequest() async throws {
        let tooMany = (0..<101).map { _ in ref(PropertyKey(function: FunctionID(UUID()), type: .batterySensor)) }
        let cases: [[String: Any]] = [
            ["keys": [Any](), "start": date(0)],
            ["keys": tooMany, "start": date(0)],
            ["keys": [ref(battery)], "start": date(0), "end": date(-1)],
            ["keys": [ref(battery)], "start": date(0), "end": date(367 * 86_400)]
        ]
        for body in cases {
            let (status, json) = try await query(body)
            XCTAssertEqual(status, .badRequest, "\(body)")
            XCTAssertNotNil(json["title"] as? String)
            XCTAssertNotNil(json["detail"] as? String)
        }
        let (status, _) = try await query(["keys": [ref(battery)], "start": date(0), "end": date(366 * 86_400)])
        XCTAssertEqual(status, .ok, "366 days are allowed")
    }

    func testTheRangeCapIs366DaysWithAProblemType() async throws {
        let (status, problem) = try await query(["keys": [ref(battery)], "start": date(0), "end": date(366 * 86_400 + 1)])
        XCTAssertEqual(status, .badRequest)
        XCTAssertEqual(problem["type"] as? String, "rangeTooLong")
        let (rangeStatus, _) = try await query(["keys": [ref(battery)], "start": date(-300 * 86_400), "end": date(60 * 86_400)])
        XCTAssertEqual(rangeStatus, .ok, "a range of 360 days is allowed")
    }

    /// Two keys with the entries 1...7 (value = entry number, newest = 7); budget 5, limitPerKey 100.
    private func budgetStore() -> PropertyKey {
        let second = PropertyKey(function: FunctionID(UUID()), type: .batterySensor)
        var store = MemoryHistoryStore()
        store.changes[battery] = (1...7).map { change($0, Double($0), Double($0)) }
        store.changes[second] = (1...7).map { change(100 + $0, Double($0), Double(10 + $0)) }
        app.historyStore = store
        return second
    }

    func testTheEntryBudgetCutsTheFirstKeyAndTheSecondContinuesInOrderWithoutLossOrDuplicates() async throws {
        let second = budgetStore()
        app.historyEntryBudget = 5
        var cursors: [String: String] = [:]   // by key label
        var collected: [String: [Int]] = ["a": [], "b": []]
        var requests = 0
        var firstAnswer: [[String: Any]] = []
        var pending: [(String, PropertyKey)] = [("a", battery), ("b", second)]
        while !pending.isEmpty {
            requests += 1
            XCTAssertLessThan(requests, 10)
            let cursorList = pending.compactMap { label, key in cursors[label].map { ["key": ref(key), "cursor": $0] } }
            var body: [String: Any] = ["keys": pending.map { ref($0.1) }, "start": date(0), "limitPerKey": 100]
            if !cursorList.isEmpty { body["cursors"] = cursorList }
            let (status, json) = try await query(body)
            XCTAssertEqual(status, .ok)
            let answer = try results(json)
            if requests == 1 { firstAnswer = answer }
            XCTAssertEqual(answer.count, pending.count, "one result per key, in request order")
            var next: [(String, PropertyKey)] = []
            var total = 0
            for (position, result) in answer.enumerated() {
                let (label, key) = pending[position]
                XCTAssertEqual(result["key"] as? [String: String], ref(key) as? [String: String], "order preserved")
                let entries = values(result["entries"])
                total += entries.count
                var soFar = try XCTUnwrap(collected[label])
                soFar += entries
                collected[label] = soFar
                if result["status"] as? String == "truncated" {
                    cursors[label] = try XCTUnwrap(result["nextCursor"] as? String, "a truncated key always has a cursor")
                    next.append((label, key))
                }
            }
            XCTAssertLessThanOrEqual(total, 5)
            pending = next
        }
        // first request: key a gets 7..3 (cut), key b is not started
        XCTAssertEqual(values(firstAnswer[0]["entries"]), [7, 6, 5, 4, 3])
        XCTAssertEqual(firstAnswer[0]["status"] as? String, "truncated")
        XCTAssertEqual(firstAnswer[1]["status"] as? String, "truncated")
        XCTAssertEqual(values(firstAnswer[1]["entries"]), [])
        XCTAssertEqual(firstAnswer[1]["nextCursor"] as? String, HistoryCursor.notStartedText)
        XCTAssertEqual(collected["a"], [7, 6, 5, 4, 3, 2, 1])
        XCTAssertEqual(collected["b"], [17, 16, 15, 14, 13, 12, 11])
    }

    func testAKeyThatFitsTheBudgetExactlyIsOkAndTheNextOneStartsOnTheNextRequest() async throws {
        let second = budgetStore()
        app.historyEntryBudget = 7
        let (_, json) = try await query(["keys": [ref(battery), ref(second)], "start": date(0)])
        let answer = try results(json)
        XCTAssertEqual(answer[0]["status"] as? String, "ok")
        XCTAssertEqual(values(answer[0]["entries"]).count, 7)
        XCTAssertEqual(answer[1]["status"] as? String, "truncated")
        XCTAssertEqual(values(answer[1]["entries"]), [])
    }

    func testLimitPerKeyIsClamped() async throws {
        let (status, json) = try await query(["keys": [ref(battery)], "start": date(-300), "limitPerKey": 5_000_000])
        XCTAssertEqual(status, .ok)
        XCTAssertEqual(values(try results(json).first?["entries"]).count, 7)
        let (_, zero) = try await query(["keys": [ref(battery)], "start": date(-300), "limitPerKey": 0])
        XCTAssertEqual(values(try results(zero).first?["entries"]).count, 1, "a limit below 1 counts as 1")
    }

    // MARK: - Sampling

    /// Changes around full hours: two in the hour before `hour`, tied ones at its last second, one per later hour.
    private func samplingStore() -> Date {
        let hour = Date(timeIntervalSince1970: ((base.timeIntervalSince1970 - 10 * 3_600) / 3_600).rounded(.down) * 3_600)
        func change(_ id: Int, _ offset: TimeInterval, _ value: Double) -> PropertyChange {
            PropertyChange(id: id, timestamp: hour.addingTimeInterval(offset), value: .number(value), origin: "homekit")
        }
        var store = MemoryHistoryStore()
        store.changes[battery] = [change(1, -3_600, 1), change(2, -1, 2), change(3, 0, 3), change(4, 3_599, 4), change(5, 3_599, 5), change(6, 3_600, 6), change(7, 4_000, 7), change(8, 9_000, 8)]
        app.historyStore = store
        return hour
    }

    private func text(_ date: Date) -> String { date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }

    func testSamplingReturnsTheNewestChangeOfEachBucketAlignedToTheEpoch() async throws {
        let hour = samplingStore()
        let (status, json) = try await query(["keys": [ref(battery)], "start": text(hour), "sampleSeconds": 3_600])
        XCTAssertEqual(status, .ok)
        let result = try XCTUnwrap(results(json).first)
        XCTAssertEqual(values(result["entries"]), [8, 7, 5], "of tied changes the one stored last counts")
        XCTAssertEqual((result["previous"] as? [String: Any])?["n"] as? Int, 2, "the state before the range is not sampled")
        XCTAssertEqual(result["status"] as? String, "ok")
        XCTAssertNotNil(result["lastReport"])
        let (_, all) = try await query(["keys": [ref(battery)], "start": text(hour)])
        XCTAssertEqual(values(try results(all).first?["entries"]), [8, 7, 6, 5, 4, 3], "without the field nothing is thinned out")
    }

    func testSampledPagesNeitherLoseNorRepeatABucket() async throws {
        let hour = samplingStore()
        var collected: [Int] = []
        var cursor: String?
        var pages = 0
        repeat {
            var body: [String: Any] = ["keys": [ref(battery)], "start": text(hour.addingTimeInterval(-7_200)), "sampleSeconds": 3_600, "limitPerKey": 1]
            if let cursor { body["cursors"] = [["key": ref(battery), "cursor": cursor]] }
            let (_, json) = try await query(body)
            let result = try XCTUnwrap(results(json).first)
            collected += values(result["entries"])
            cursor = result["nextCursor"] as? String
            pages += 1
        } while cursor != nil && pages < 10
        XCTAssertEqual(collected, [8, 7, 5, 2])
        XCTAssertEqual(pages, 4)
    }

    func testASampleLengthOutsideItsBoundsIsABadRequest() async throws {
        for seconds in [0, -3_600, 3_599, 31 * 86_400 + 1] {
            let (status, problem) = try await query(["keys": [ref(battery)], "start": date(0), "sampleSeconds": seconds])
            XCTAssertEqual(status, .badRequest, "\(seconds)")
            XCTAssertEqual(problem["type"] as? String, "invalidSampleSeconds")
        }
        for seconds in [3_600, 31 * 86_400] {
            let (status, _) = try await query(["keys": [ref(battery)], "start": date(0), "sampleSeconds": seconds])
            XCTAssertEqual(status, .ok, "\(seconds)")
        }
    }

    func testTheLastReportComesWithTheFirstPageOnly() async throws {
        let (_, json) = try await query(["keys": [ref(battery)], "start": date(0)])
        XCTAssertNotNil(try results(json).first?["lastReport"] as? String)
    }

    // MARK: - Version, auth

    func testEveryResponseCarriesTheApiVersion() async throws {
        let (status, _, headers) = try await send(.GET, "/homes", token: token)
        XCTAssertEqual(status, .ok)
        XCTAssertEqual(headers.first(name: "X-API-Version"), "2")
        let (refused, _, refusedHeaders) = try await send(.GET, "/homes")
        XCTAssertEqual(refused, .unauthorized)
        XCTAssertEqual(refusedHeaders.first(name: "X-API-Version"), "2")
    }

    func testHistoryQueryRequiresAuthentication() async throws {
        let (status, _, _) = try await send(.POST, "/history/query", body: ["keys": [ref(battery)], "start": date(0)])
        XCTAssertEqual(status, .unauthorized)
    }

    func testHistoryQueryRejectsAWrongToken() async throws {
        let (status, _, _) = try await send(.POST, "/history/query", body: ["keys": [ref(battery)], "start": date(0)], token: "wrong-token")
        XCTAssertEqual(status, .unauthorized)
    }

    func testPropertiesRequireAuthentication() async throws {
        let (status, _, _) = try await send(.GET, "/properties")
        XCTAssertEqual(status, .unauthorized)
    }

    func testPropertiesRejectAWrongToken() async throws {
        let (status, _, _) = try await send(.GET, "/properties", token: "wrong-token")
        XCTAssertEqual(status, .unauthorized)
    }

    func testHomesRequireAuthentication() async throws {
        let (status, _, _) = try await send(.GET, "/homes")
        XCTAssertEqual(status, .unauthorized)
    }

    func testHomesRejectAWrongToken() async throws {
        let (status, _, _) = try await send(.GET, "/homes", token: "wrong-token")
        XCTAssertEqual(status, .unauthorized)
    }

    // MARK: - Homes and properties

    func testHomesCarryTheTimeZoneAndLocation() async throws {
        let (_, json, _) = try await send(.GET, "/homes", token: token)
        let homes = try XCTUnwrap(json["array"] as? [[String: Any]])
        XCTAssertEqual(homes.count, 1)
        XCTAssertEqual(homes[0]["name"] as? String, "Zuhause")
        XCTAssertEqual(homes[0]["timeZone"] as? String, "America/New_York")
        XCTAssertEqual((homes[0]["location"] as? [String: Any])?["latitude"] as? Double, 52.5)
    }

    func testPropertiesListPlaceKindAndCurrentValueAndFilter() async throws {
        let radiator = testKey(placeId: "Bad", name: "Thermo", characteristic: .temperatureSensor)
        let place = try XCTUnwrap(radiator.testPlace)
        let planKey = testPlanTargetKey(room: "Bad")
        app.functionDirectory = StaticFunctionDirectory([FunctionEntry(key: radiator, place: place)], levels: testLevels(rooms: [(testHome, "Bad")]))
        app.storageReader = MemoryStorage(seed: [
            EntityStorageItem(key: radiator, timestamp: base, temperatureInC: .init(value: 21.5, unit: .celsius)),
            EntityStorageItem(key: planKey, timestamp: base, targetTemperatureInC: 20, origin: .server)
        ])

        let (_, all, _) = try await send(.GET, "/properties", token: token)
        let properties = try XCTUnwrap(all["array"] as? [[String: Any]])
        XCTAssertEqual(properties.count, 2)
        let thermo = try XCTUnwrap(properties.first { $0["valueKind"] as? String == "temperatureSensor" })
        XCTAssertEqual((thermo["current"] as? [String: Any])?["n"] as? Double, 21.5)
        XCTAssertEqual((thermo["place"] as? [String: Any])?["roomName"] as? String, "Bad")
        XCTAssertEqual((thermo["place"] as? [String: Any])?["deviceName"] as? String, "Thermo")
        XCTAssertEqual((thermo["place"] as? [String: Any])?["homeName"] as? String, "Zuhause")

        let (_, rooms, _) = try await send(.GET, "/properties?level=room", token: token)
        XCTAssertEqual((rooms["array"] as? [[String: Any]])?.compactMap { $0["valueKind"] as? String }, ["targetTemperature"])
        let (_, typed, _) = try await send(.GET, "/properties?type=temperatureSensor&room=\(RoomID.test("Bad").raw.uuidString)", token: token)
        XCTAssertEqual((typed["array"] as? [[String: Any]])?.count, 1)
        let (bad, _, _) = try await send(.GET, "/properties?level=galaxy", token: token)
        XCTAssertEqual(bad, .badRequest)
    }
}
