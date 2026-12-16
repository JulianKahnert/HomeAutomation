//
//  ServerClientHeatingTests.swift
//  ControllerTests
//

import Foundation
import HAModels
import HTTPTypes
import OpenAPIRuntime
@testable import ServerClient
import Synchronization
import Testing

/// A server in memory behind a `ClientTransport`: it answers `POST /history/query`, `GET /heating/rooms` and
/// `GET /journal/commands` from the data it is given, the way the real server does (newest first, a cursor per key, a weak
/// ETag), and remembers every request.
final class FakeServer: ClientTransport, Sendable {
    struct Request: Sendable {
        let operationID: String
        let ifNoneMatch: String?
        let body: [String: any Sendable]?
    }

    private let state = Mutex<(items: [EntityStorageItem], commands: [ActionLogItem], rooms: [HeatingRoomSources], requests: [Request])>(([], [], [], []))
    /// At most this many entries per key and request, however many the client asks for: forces the cursor.
    let pageSize: Int
    /// `GET /heating/rooms` answers only once this many such requests are in: makes calls overlap.
    let holdRoomsUntil: Int
    /// The range the real server takes per request (`OpenAPIController.maxHistoryRange`).
    static let maxRange: TimeInterval = 366 * 24 * 3_600
    /// The entries the real server returns per request across all keys (`historyEntryBudget`).
    let budget: Int

    init(items: [EntityStorageItem], commands: [ActionLogItem] = [], rooms: [HeatingRoomSources], pageSize: Int = 5_000, holdRoomsUntil: Int = 0, budget: Int = 100_000) {
        self.budget = budget
        state.withLock { $0 = (items, commands, rooms, []) }
        self.pageSize = pageSize
        self.holdRoomsUntil = holdRoomsUntil
    }

    var requests: [Request] { state.withLock { $0.requests } }
    func count(_ operationID: String) -> Int { requests.filter { $0.operationID == operationID }.count }

    // MARK: Transport

    func send(_ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String) async throws -> (HTTPResponse, HTTPBody?) {
        var bodyJSON: [String: any Sendable]?
        if let body {
            let data = try await Data(collecting: body, upTo: 10_000_000)
            bodyJSON = try JSONSerialization.jsonObject(with: data) as? [String: any Sendable]
        }
        state.withLock { $0.requests.append(Request(operationID: operationID, ifNoneMatch: request.headerFields[.ifNoneMatch], body: bodyJSON)) }
        let (status, headers, json): (HTTPResponse.Status, [(HTTPField.Name, String)], Any)
        switch operationID {
        case "getHeatingRooms":
            while count("getHeatingRooms") < holdRoomsUntil { try await Task.sleep(for: .milliseconds(5)) }
            let rooms = state.withLock { $0.rooms }.map(Self.configJSON)
            let tag = "W/\"\(rooms.description.hashValue)\""
            if request.headerFields[.ifNoneMatch] == tag { (status, headers, json) = (.notModified, [], NSNull()) } else { (status, headers, json) = (.ok, [(.eTag, tag)], rooms) }
        case "queryHistory":
            (status, headers, json) = (.ok, [], try historyAnswer(bodyJSON ?? [:]))
        case "getJournalCommands":
            (status, headers, json) = (.ok, [], commandsAnswer(request.path ?? ""))
        default:
            (status, headers, json) = (.notFound, [], NSNull())
        }
        var response = HTTPResponse(status: status)
        response.headerFields[.contentType] = "application/json"
        if let name = HTTPField.Name("X-API-Version") { response.headerFields[name] = "2" }
        for (name, value) in headers { response.headerFields[name] = value }
        if status == .notModified { return (response, nil) }
        return (response, HTTPBody(try JSONSerialization.data(withJSONObject: json)))
    }

    // MARK: History

    private func date(_ date: Date) -> String { date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
    private func parse(_ text: String) -> Date? { try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) }

    private func entry(_ item: EntityStorageItem, origin: Bool) -> [String: Any] {
        var entry: [String: Any] = ["t": date(item.timestamp)]
        switch item.value {
        case .number(let number)?: entry["n"] = number
        case .bool(let flag)?: entry["b"] = flag
        case .text(let text)?: entry["s"] = text
        case nil: break
        }
        if origin { entry["o"] = item.origin.rawValue }
        return entry
    }

    private func historyAnswer(_ body: [String: any Sendable]) throws -> [String: Any] {
        let keys = (body["keys"] as? [[String: String]] ?? []).compactMap { ref -> PropertyKey? in
            guard let level = ref["level"].flatMap(PropertyOwner.Level.init), let id = ref["id"].flatMap(UUID.init), let type = ref["characteristicType"].flatMap(CharacteristicsType.init) else { return nil }
            return PropertyKey(owner: PropertyOwner(level: level, id: id), type: type)
        }
        guard keys.count <= 100 else { throw FakeServerError.tooManyKeys }
        let start = (body["start"] as? String).flatMap(parse) ?? .distantPast
        let end = (body["end"] as? String).flatMap(parse) ?? Date()
        guard end.timeIntervalSince(start) <= Self.maxRange else { throw FakeServerError.rangeTooLong }
        let origin = body["includeOrigin"] as? Bool ?? false
        let cursors = Dictionary(uniqueKeysWithValues: (body["cursors"] as? [[String: Any]] ?? []).compactMap { entry -> (String, Int)? in
            guard let key = entry["key"] as? [String: String], let id = key["id"], let type = key["characteristicType"], let cursor = (entry["cursor"] as? String).flatMap(Int.init) else { return nil }
            return ("\(id)/\(type)", cursor)
        })
        let items = state.withLock { $0.items }
        var results: [[String: Any]] = []
        var budget = self.budget
        for key in keys {
            let newestFirst = items.filter { $0.key == key }.sorted { $0.timestamp > $1.timestamp }
            let inRange = newestFirst.filter { $0.timestamp >= start && $0.timestamp < end }
            let skip = cursors["\(key.owner.rawID.uuidString)/\(key.type.rawValue)"] ?? 0
            let page = Array(inRange.dropFirst(skip).prefix(min(pageSize, budget)))
            budget -= page.count
            let hasMore = skip + page.count < inRange.count
            var result: [String: Any] = ["key": ["level": key.owner.level.rawValue, "id": key.owner.rawID.uuidString, "characteristicType": key.type.rawValue],
                                         "status": hasMore ? "truncated" : "ok",
                                         "valueKind": key.type.rawValue,
                                         "entries": page.map { entry($0, origin: origin) }]
            if hasMore { result["nextCursor"] = String(skip + page.count) }
            if !hasMore, body["includePrevious"] as? Bool ?? true, let previous = newestFirst.first(where: { $0.timestamp < start }) { result["previous"] = entry(previous, origin: origin) }
            if skip == 0, let newest = newestFirst.first { result["lastReport"] = date(newest.lastReport ?? newest.timestamp) }
            results.append(result)
        }
        return ["results": results]
    }

    private func commandsAnswer(_ path: String) -> [String: Any] {
        let query = URLComponents(string: "http://x\(path)")?.queryItems ?? []
        let functions = Set(query.filter { $0.name == "function" }.compactMap { $0.value })
        let start = query.first { $0.name == "start" }?.value.flatMap(parse) ?? .distantPast
        let end = query.first { $0.name == "end" }?.value.flatMap(parse) ?? Date()
        precondition(query.contains { $0.name == "start" } && end.timeIntervalSince(start) <= Self.maxRange, "the real server answers 400")
        let matching = state.withLock { $0.commands }
            .filter { $0.key.function.map { functions.contains($0.raw.uuidString) } ?? false && $0.timestamp >= start && $0.timestamp < end && $0.isExecutedHeatingWrite }
            .sorted { $0.timestamp < $1.timestamp }
        return ["commands": matching.map { command -> [String: Any] in
            var json: [String: Any] = ["id": command.id.uuidString, "timestamp": date(command.timestamp),
                                       "key": Self.ref(command.key), "actionName": command.actionName,
                                       "reason": command.reason?.rawValue ?? "", "status": command.status.rawValue]
            if let value = command.value { json["value"] = value }
            return json
        }]
    }

    static func ref(_ key: PropertyKey) -> [String: String] {
        ["level": key.owner.level.rawValue, "id": key.owner.rawID.uuidString, "characteristicType": key.type.rawValue]
    }

    static func configJSON(_ room: HeatingRoomSources) -> [String: Any] {
        func radiator(_ radiator: HeatingRoomSources.Radiator) -> [String: Any] {
            var json: [String: Any] = ["name": radiator.name, "temperatureKey": ref(radiator.temperatureKey), "valvePositionKey": ref(radiator.valvePositionKey),
                                       "functions": radiator.functions.map(\.raw.uuidString).sorted()]
            if let key = radiator.targetTemperatureKey { json["targetTemperatureKey"] = ref(key) }
            return json
        }
        return ["roomId": room.roomID.raw.uuidString,
                "name": room.name,
                "shortName": room.shortName ?? room.name,
                "homeTimeZone": room.timeZone.identifier,
                "plan": (room.plan?.schedules ?? []).map { schedule in
                    ["weekdays": schedule.weekdays.map(\.wireName),
                     "switchPoints": schedule.switchPoints.map { ["hour": $0.hour, "minute": $0.minute, "targetInC": $0.targetInC] }]
                },
                "planTargetKey": ref(room.planTargetKey),
                "radiators": room.radiators.map(radiator),
                "roomSensors": room.roomSensors.map { ["name": $0.name, "key": ref($0.key)] },
                "contacts": room.contacts.map { ["kind": $0.source.rawValue, "name": $0.name, "key": ref($0.key)] },
                "followsFireplace": room.followsFireplace,
                "journalFunctions": room.journalFunctions.map(\.raw.uuidString).sorted()]
    }
}

enum FakeServerError: Error { case tooManyKeys, rangeTooLong }

@Suite("Heating built in the app over the generic endpoints")
struct ServerClientHeatingTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func key(_ type: CharacteristicsType, _ owner: PropertyOwner = .function(FunctionID(UUID()))) -> PropertyKey {
        PropertyKey(owner: owner, type: type)
    }

    private func room(_ name: String, contact: Bool = false, timeZone: String = "Europe/Berlin") -> HeatingRoomSources {
        let roomID = RoomID(UUID())
        let heating = FunctionID(UUID())
        var room = HeatingRoomSources(roomID: roomID,
                                      name: name,
                                      radiators: [.init(name: "Thermo",
                                                        temperatureKey: key(.temperatureSensor),
                                                        valvePositionKey: key(.valvePosition),
                                                        targetTemperatureKey: key(.targetTemperature),
                                                        functions: [heating])],
                                      roomSensors: [.init(name: "Sensor", key: key(.temperatureSensor))],
                                      timeZone: TimeZone(identifier: timeZone) ?? .gmt,
                                      plan: HeatingPlan([.init(weekdays: [.sunday, .monday, .tuesday, .wednesday, .thursday, .friday, .saturday], switchPoints: [.init(hour: 6, targetInC: 21), .init(hour: 22, targetInC: 17)])]),
                                      contacts: contact ? [.init(source: .window, name: "Fenster", key: key(.contactSensor))] : [])
        room.shortName = name.prefix(3).description
        return room
    }

    /// Readings every few minutes for the room's thermometers and valve, plus plan targets.
    private func data(for rooms: [HeatingRoomSources]) -> [EntityStorageItem] {
        var items: [EntityStorageItem] = []
        for (roomIndex, room) in rooms.enumerated() {
            for step in 0..<400 {
                let at = now.addingTimeInterval(-Double(step) * 1_800)
                let base = 18 + Double(roomIndex) + Double(step % 7) * 0.25
                items.append(EntityStorageItem(key: room.radiators[0].temperatureKey, timestamp: at, temperatureInC: .init(value: base + 1, unit: .celsius)))
                items.append(EntityStorageItem(key: room.roomSensors[0].key, timestamp: at.addingTimeInterval(7), temperatureInC: .init(value: base, unit: .celsius)))
                items.append(EntityStorageItem(key: room.radiators[0].valvePositionKey, timestamp: at, valvePositionPercent: step % 100))
            }
            items.append(EntityStorageItem(key: room.planTargetKey, timestamp: now.addingTimeInterval(-3 * 86_400), targetTemperatureInC: 20, origin: .server))
            items.append(EntityStorageItem(key: room.planTargetKey, timestamp: now.addingTimeInterval(-2 * 3_600), targetTemperatureInC: 21, origin: .server))
        }
        return items
    }

    private func client(_ server: FakeServer) -> ServerClient {
        ServerClient(url: URL(string: "http://localhost:8080")!, transport: server)
    }

    /// The builders run over the data itself, not over the wire: what the client built from the answers must equal it.
    private func direct(_ rooms: [HeatingRoomSources], items: [EntityStorageItem], commands: [ActionLogItem] = []) -> HeatingRoomDetailBuilder {
        HeatingRoomDetailBuilder(history: ItemHistory(items: items), commands: ListedCommands(commands: commands), now: { now })
    }

    @Test("the overview built from the wire answers equals the builder run directly over the same data (wire fidelity)")
    func overviewSurvivesTheWire() async throws {
        let rooms = [room("Bad"), room("Küche"), room("Wohnzimmer")]
        let items = data(for: rooms)
        let server = FakeServer(items: items, rooms: rooms)

        let overview = try await client(server).getHeatingOverview(now: { now })

        let expected = try await HeatingOverviewBuilder(detail: direct(rooms, items: items)).overview(for: rooms)
        #expect(overview == expected)
        #expect(overview.rooms.count == 3)
        #expect(!overview.heatmap.isEmpty)
        #expect(overview.rooms.allSatisfy { $0.ist != nil })
        #expect(server.count("queryHistory") == 1, "the week of all rooms is one history request")
        #expect(server.count("getJournalCommands") == 0)
        #expect(server.count("getHeatingRooms") == 1)
    }

    @Test("the room detail built from the wire answers, events included, equals the builder run directly over the same data (wire fidelity)")
    func detailSurvivesTheWire() async throws {
        let bad = room("Bad", contact: true)
        var items = data(for: [bad])
        let window = bad.contacts[0].key
        items.append(EntityStorageItem(key: window, timestamp: now.addingTimeInterval(-3_600), isContactOpen: true))
        items.append(EntityStorageItem(key: window, timestamp: now.addingTimeInterval(-1_800), isContactOpen: false, origin: .homekit))
        let radiator = bad.radiators[0]
        let functionKey = PropertyKey(function: radiator.functions.first.unwrapped, type: .heating)
        let commands = [
            ActionLogItem(timestamp: now.addingTimeInterval(-3_600 + 600), action: .setHeating(functionKey, active: false), reason: .window),
            ActionLogItem(timestamp: now.addingTimeInterval(-7_200), action: .setTargetTemperature(PropertyKey(function: radiator.functions.first.unwrapped, type: .targetTemperature), celsius: 21), reason: .plan)
        ]
        let server = FakeServer(items: items, commands: commands, rooms: [bad])

        let detail = try await client(server).getHeatingRoom(roomID: bad.roomID, range: .day, now: { now })

        let expected = try await direct([bad], items: items, commands: commands).detail(for: bad, range: .day)
        #expect(detail == expected)
        #expect(!detail.events.isEmpty, "the events came through: \(detail.events.map(\.title))")
        #expect(detail.events.contains { $0.source == .window && $0.end != nil })
        #expect(server.count("queryHistory") == 1)
        #expect(server.count("getJournalCommands") == 1)
    }

    @Test("a truncated key is followed by its cursor until the series is complete: the result equals the builder over the same data (wire fidelity)")
    func followsTheCursor() async throws {
        let bad = room("Bad")
        let items = data(for: [bad])
        let server = FakeServer(items: items, rooms: [bad], pageSize: 50)

        let detail = try await client(server).getHeatingRoom(roomID: bad.roomID, range: .week, now: { now })

        let expected = try await direct([bad], items: items).detail(for: bad, range: .week, includeEvents: true)
        #expect(detail == expected)
        #expect(server.count("queryHistory") > 1)
    }

    @Test("more than a hundred keys are split into requests of at most a hundred")
    func splitsTheKeys() async throws {
        let rooms = (0..<30).map { room("Raum \($0)") }
        let items = data(for: rooms)
        let server = FakeServer(items: items, rooms: rooms)

        let overview = try await client(server).getHeatingOverview(now: { now })

        #expect(overview.rooms.count == 30)
        #expect(server.count("queryHistory") == 2)
        #expect(server.requests.filter { $0.operationID == "queryHistory" }.allSatisfy { ($0.body?["keys"] as? [Any])?.count ?? 0 <= 100 })
    }

    @Test("the rooms are kept with their ETag and asked for again with it")
    func roomsAreRevalidated() async throws {
        let rooms = [room("Bad")]
        let server = FakeServer(items: data(for: rooms), rooms: rooms)
        let client = client(server)

        let first = try await client.getHeatingRooms()
        let second = try await client.getHeatingRooms()

        #expect(first == second)
        let asked = server.requests.filter { $0.operationID == "getHeatingRooms" }
        #expect(asked.count == 2)
        #expect(asked[0].ifNoneMatch == nil)
        #expect(asked[1].ifNoneMatch?.hasPrefix("W/") == true)
    }

    @Test("overlapping calls each send and read their own ETag and keep the rooms")
    func overlappingCallsKeepTheirOwnETag() async throws {
        let rooms = [room("Bad")]
        let server = FakeServer(items: [], rooms: rooms, holdRoomsUntil: 2)
        let client = client(server)

        async let one = client.getHeatingRooms()
        async let two = client.getHeatingRooms()
        let (first, second) = try await (one, two)

        #expect(first == rooms)
        #expect(second == rooms)
        let third = try await client.getHeatingRooms()
        #expect(third == rooms)
        let asked = server.requests.filter { $0.operationID == "getHeatingRooms" }
        #expect(asked.count == 3)
        #expect(asked[0].ifNoneMatch == nil && asked[1].ifNoneMatch == nil, "neither overlapping call saw the other's tag")
        #expect(asked[2].ifNoneMatch?.hasPrefix("W/") == true, "the answers were kept")
    }

    @Test("a history of 90 and of 365 days is one request series with the state before the range, none lost or doubled", arguments: [90, 365])
    func longHistoryIsOneSeries(days: Int) async throws {
        let battery = key(.batterySensor)
        let day: TimeInterval = 86_400
        // One change every two days over days + 10, the oldest before the range.
        let items = (0..<(days / 2 + 5)).compactMap { EntityStorageItem(key: battery, timestamp: now.addingTimeInterval(-Double($0) * 2 * day), value: .number(Double(1_000 - $0)), origin: .homekit) }
        let server = FakeServer(items: items, rooms: [], pageSize: 60)
        let client = client(server)
        let start = now.addingTimeInterval(-Double(days) * day)

        var collected: [EntityHistoryItem] = []
        var cursor: String?
        repeat {
            let page = try await client.getHistory(key: battery, start: start, end: now, cursor: cursor, limit: 1_000)
            collected += page.items
            cursor = page.nextCursor
        } while cursor != nil

        let inRange = items.filter { $0.timestamp >= start && $0.timestamp < now }.sorted { $0.timestamp > $1.timestamp }
        let previous = items.filter { $0.timestamp < start }.max { $0.timestamp < $1.timestamp }
        #expect(collected.dropLast().map(\.timestamp) == inRange.map(\.timestamp))
        #expect(collected.last?.timestamp == previous?.timestamp)
        #expect(server.count("queryHistory") == (inRange.count + 59) / 60)
        for request in server.requests where request.operationID == "queryHistory" {
            #expect(request.body?["start"] as? String == start.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)), "the range is never split")
        }
    }

    @Test("a function history over 365 days (the battery card) answers instead of failing with rangeTooLong")
    func yearOfAFunctionHistory() async throws {
        let function = UUID()
        let battery = PropertyKey(function: FunctionID(function), type: .batterySensor)
        let items = (0..<365).compactMap { EntityStorageItem(key: battery, timestamp: now.addingTimeInterval(-Double($0) * 86_400 - 60), value: .number(Double(400 - $0)), origin: .homekit) }
        let client = client(FakeServer(items: items, rooms: []))

        var count = 0
        var cursor: String?
        repeat {
            let page = try await client.getFunctionHistory(functionId: function, valueKind: "batterySensor", start: now.addingTimeInterval(-365 * 86_400), end: now, cursor: cursor, limit: 1_000, includePrevious: true)
            count += page.items.count
            cursor = page.nextCursor
        } while cursor != nil
        #expect(count == 365)
    }

    @Test("the journal over 365 days is one request series")
    func longJournalRangeIsOneSeries() async throws {
        let rooms = [room("Bad")]
        let function = try #require(rooms[0].radiators[0].functions.first)
        let target = PropertyKey(function: function, type: .targetTemperature)
        let day: TimeInterval = 86_400
        let commands = (0..<9).map { ActionLogItem(timestamp: now.addingTimeInterval(-Double($0) * 40 * day - 3_600), action: .setTargetTemperature(target, celsius: 20), reason: .plan) }
        let server = FakeServer(items: [], commands: commands, rooms: rooms)

        let found = try await client(server).getJournalCommands(functions: [function], start: now.addingTimeInterval(-365 * day), end: now)

        #expect(found.map(\.timestamp) == commands.map(\.timestamp).sorted())
        #expect(server.count("getJournalCommands") == 1)
    }

    @Test("keys the server's entry budget cuts or does not reach are continued until every entry is in")
    func budgetTruncatedKeysAreContinued() async throws {
        let rooms = [room("Bad")]
        let keyA = key(.batterySensor)
        let keyB = PropertyKey(function: FunctionID(UUID()), type: .batterySensor)
        let itemsA = (0..<7).compactMap { EntityStorageItem(key: keyA, timestamp: now.addingTimeInterval(-Double($0) * 60 - 60), value: .number(Double($0)), origin: .homekit) }
        let itemsB = (0..<7).compactMap { EntityStorageItem(key: keyB, timestamp: now.addingTimeInterval(-Double($0) * 60 - 60), value: .number(Double(10 + $0)), origin: .homekit) }
        let server = FakeServer(items: itemsA + itemsB, rooms: rooms, budget: 5)
        let reader = ServerHistoryReader(client: client(server))

        let series = try await reader.history(of: [keyA, keyB], start: now.addingTimeInterval(-3_600), end: now)

        #expect(series[keyA]?.entries.map(\.timestamp) == itemsA.map(\.timestamp).sorted())
        #expect(series[keyB]?.entries.map(\.timestamp) == itemsB.map(\.timestamp).sorted())
        #expect(server.count("queryHistory") == 3)
    }

    @Test("the server's API version is read from its answers")
    func apiVersion() async throws {
        let rooms = [room("Bad")]
        let client = client(FakeServer(items: [], rooms: rooms))
        #expect(client.serverAPIVersion == nil)

        _ = try await client.getHeatingRooms()

        #expect(client.serverAPIVersion == 2)
        #expect(client.serverAPIVersion == ServerClient.supportedAPIVersion)
    }

    @Test("a room the server does not know is not found")
    func unknownRoom() async throws {
        let client = client(FakeServer(items: [], rooms: [room("Bad")]))
        await #expect(throws: ServerClientError.notFound) {
            _ = try await client.getHeatingRoom(roomID: RoomID(UUID()), range: .day, now: { now })
        }
    }

    @Test("the room config is rebuilt as heating sources, minus what this client does not know")
    func configMapping() async throws {
        let bad = room("Bad", contact: true)
        let server = FakeServer(items: [], rooms: [bad])
        let rooms = try await client(server).getHeatingRooms()
        #expect(rooms == [bad])
        #expect(rooms[0].timeZone.identifier == "Europe/Berlin")
        #expect(rooms[0].plan?.schedules.first?.switchPoints.map(\.hour) == [6, 22])
        #expect(rooms[0].shortName == "Bad")
    }
}

/// The history read straight from the items, the way the database-backed reader answers it.
private struct ItemHistory: HeatingHistoryReading {
    let items: [EntityStorageItem]

    func history(of keys: [PropertyKey], start: Date, end: Date) async throws -> [PropertyKey: HeatingHistorySeries] {
        var result: [PropertyKey: HeatingHistorySeries] = [:]
        for key in Set(keys) {
            let sorted = items.filter { $0.key == key }.sorted { $0.timestamp < $1.timestamp }
            result[key] = HeatingHistorySeries(previous: sorted.last { $0.timestamp < start },
                                               entries: sorted.filter { $0.timestamp >= start && $0.timestamp < end },
                                               lastReport: sorted.last.map { $0.lastReport ?? $0.timestamp })
        }
        return result
    }
}

private struct ListedCommands: HeatingCommandReading {
    let commands: [ActionLogItem]

    func heatingWrites(functions: Set<FunctionID>, start: Date, end: Date) async throws -> [ActionLogItem] {
        let from = start.addingTimeInterval(-HeatingCommandLookback.interval)
        return commands.filter { $0.isExecutedHeatingWrite && ($0.key.function.map(functions.contains) ?? false) && $0.timestamp >= from && $0.timestamp < end }
            .sorted { $0.timestamp < $1.timestamp }
    }
}
