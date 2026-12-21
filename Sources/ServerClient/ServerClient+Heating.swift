//
//  ServerClient+Heating.swift
//  ServerClient
//

import Foundation
import HAModels
import OpenAPIRuntime

/// The heating screens are built in the app, with the builders of `HAModels`, over generic reads: the room configuration
/// (`GET /heating/rooms`), one `POST /history/query` per screen load and the executed commands (`GET /journal/commands`).
extension ServerClient {
    /// The heating rooms, resolved to keys. The answer is kept with its `ETag`; the next call asks with it and gets the
    /// kept rooms back while the configuration did not change.
    public func getHeatingRooms() async throws -> [HeatingRoomSources] {
        let cached = heatingRoomsCache.withLock { $0 }
        // Per call: concurrent calls neither send each other's `ETag` nor read each other's answer.
        let conditional = ConditionalRequest(send: cached?.etag)
        let response = try await ClientHooks.$conditional.withValue(conditional) { try await client.getHeatingRooms() }
        switch response {
        case .ok(let answer):
            let rooms = try answer.body.json.compactMap(HeatingRoomSources.init)
            if let etag = conditional.received { heatingRoomsCache.withLock { $0 = (etag, rooms) } }
            return rooms
        case .notModified:
            guard let cached else { throw ServerClientError.unexpected(status: 304) }
            return cached.rooms
        case .undocumented(let status, _):
            throw ServerClientError(undocumentedStatus: status)
        }
    }

    /// The executed heating commands to `functions` in `start ..< end`, oldest first; follows the pages. The server takes 366
    /// days per request; the app asks for no more.
    public func getJournalCommands(functions: Set<FunctionID>, start: Date, end: Date) async throws -> [ActionLogItem] {
        guard !functions.isEmpty, end > start else { return [] }
        var commands: [ActionLogItem] = []
        var cursor: String?
        repeat {
            let response = try await client.getJournalCommands(query: .init(function: functions.map(\.raw.uuidString).sorted(), start: start, end: end, limit: 1_000, cursor: cursor))
            switch response {
            case .ok(let answer):
                let page = try answer.body.json
                commands += page.commands.compactMap(ActionLogItem.init)
                cursor = page.nextCursor
            case .badRequest(let problem):
                throw ServerClientError.badRequest(detail: (try? problem.body.json.detail) ?? (try? problem.body.json.title))
            case .undocumented(let status, _):
                throw ServerClientError(undocumentedStatus: status)
            }
        } while cursor != nil
        return commands
    }

    /// The builder over this server: its history and command reads are the two endpoints above.
    func heatingBuilder(now: @escaping @Sendable () -> Date = { Date() }) -> HeatingRoomDetailBuilder {
        HeatingRoomDetailBuilder(history: ServerHistoryReader(client: self), commands: ServerCommandReader(client: self), now: now)
    }

    /// The overview of all heating rooms: actual, plan target and source per room, and the heatmap. One history request
    /// (more only when the rooms need over 100 keys) covers the week of all rooms.
    public func getHeatingOverview(now: @escaping @Sendable () -> Date = { Date() }) async throws -> HeatingOverview {
        let rooms = try await getHeatingRooms()
        return try await HeatingOverviewBuilder(detail: heatingBuilder(now: now)).overview(for: rooms)
    }

    /// The time grid of a heating room (glossary: actual, plan target, Δ). Throws `ServerClientError.notFound` when the
    /// server has no heating room of that id.
    public func getHeatingRoom(roomID: RoomID, range: HeatingRange, now: @escaping @Sendable () -> Date = { Date() }) async throws -> HeatingRoomDetail {
        guard let room = try await getHeatingRooms().first(where: { $0.roomID == roomID }) else { throw ServerClientError.notFound }
        return try await heatingBuilder(now: now).detail(for: room, range: range)
    }
}

/// ``HeatingHistoryReading`` over `POST /history/query`: all keys in one request (100 at most per request), the pages of a
/// truncated key by its cursor.
struct ServerHistoryReader: HeatingHistoryReading {
    let client: ServerClient

    func history(of keys: [PropertyKey], start: Date, end: Date) async throws -> [PropertyKey: HeatingHistorySeries] {
        try await history(of: keys, start: start, end: end, includeOrigin: true)
    }

    func history(of keys: [PropertyKey], start: Date, end: Date, includeOrigin: Bool) async throws -> [PropertyKey: HeatingHistorySeries] {
        try await history(of: keys, start: start, end: end, includeOrigin: includeOrigin, sampleSeconds: nil)
    }

    /// - Parameter sampleSeconds: Only the newest change per time bucket of this length; every change when `nil`.
    func history(of keys: [PropertyKey], start: Date, end: Date, includeOrigin: Bool, sampleSeconds: Int?) async throws -> [PropertyKey: HeatingHistorySeries] {
        var series: [PropertyKey: HeatingHistorySeries] = [:]
        let unique = Array(Set(keys))
        for first in stride(from: 0, to: unique.count, by: ServerClient.maxHistoryKeys) {
            var pending = Array(unique[first..<min(first + ServerClient.maxHistoryKeys, unique.count)])
            var cursors: [PropertyKey: String] = [:]
            var collected: [PropertyKey: [EntityStorageItem]] = [:]
            while !pending.isEmpty {
                var next: [PropertyKey] = []
                for result in try await client.queryHistory(keys: pending, start: start, end: end, includePrevious: true, includeOrigin: includeOrigin, sampleSeconds: sampleSeconds, cursors: cursors) {
                    let key = result.key
                    collected[key, default: []] += result.entries.map { Self.item($0, key: key) }
                    var found = series[key] ?? HeatingHistorySeries()
                    found.lastReport = found.lastReport ?? result.lastReport
                    found.previous = result.previous.map { Self.item($0, key: key) } ?? found.previous
                    series[key] = found
                    // A truncated key without entries was not reached by the server's entry budget: its cursor starts it.
                    if result.status == "truncated", let cursor = result.nextCursor {
                        cursors[key] = cursor
                        next.append(key)
                    }
                }
                pending = next
            }
            for (key, items) in collected {
                // The server answers newest first.
                series[key]?.entries = items.sorted { $0.timestamp < $1.timestamp }
            }
        }
        return series
    }

    private static func item(_ item: EntityHistoryItem, key: PropertyKey) -> EntityStorageItem {
        let origin = item.origin.map(Origin.init(rawValue:)) ?? .homekit
        if let value = item.value, let stored = EntityStorageItem(key: key, timestamp: item.timestamp, value: value, origin: origin) { return stored }
        return EntityStorageItem(key: key, timestamp: item.timestamp, origin: origin)
    }
}

/// ``HeatingCommandReading`` over `GET /journal/commands`, reaching back ``HeatingCommandLookback/interval`` before the range.
struct ServerCommandReader: HeatingCommandReading {
    let client: ServerClient

    func heatingWrites(functions: Set<FunctionID>, start: Date, end: Date) async throws -> [ActionLogItem] {
        try await client.getJournalCommands(functions: functions, start: start.addingTimeInterval(-HeatingCommandLookback.interval), end: end)
    }
}

extension HeatingRoomSources {
    /// The room as `GET /heating/rooms` describes it; `nil` for a room whose id is no UUID. A radiator, sensor or contact
    /// whose key this client does not know (a newer server) is left out, and so is a contact of a kind it does not know.
    init?(_ config: Components.Schemas.HeatingRoomConfig) {
        guard let id = UUID(uuidString: config.roomId) else { return nil }
        let radiators: [Radiator] = config.radiators.compactMap { radiator in
            guard let temperature = PropertyKey(radiator.temperatureKey), let valve = PropertyKey(radiator.valvePositionKey) else { return nil }
            return Radiator(name: radiator.name,
                            temperatureKey: temperature,
                            valvePositionKey: valve,
                            targetTemperatureKey: radiator.targetTemperatureKey.flatMap(PropertyKey.init),
                            functions: Set(radiator.functions.compactMap(UUID.init(uuidString:)).map(FunctionID.init)))
        }
        let sensors: [RoomSensor] = config.roomSensors.compactMap { sensor in
            PropertyKey(sensor.key).map { RoomSensor(name: sensor.name, key: $0) }
        }
        let contacts: [Contact] = config.contacts.compactMap { contact in
            guard let source = HeatingEventSource(rawValue: contact.kind), source == .window || source == .fireplace, let key = PropertyKey(contact.key) else { return nil }
            return Contact(source: source, name: contact.name, key: key)
        }
        let plan = HeatingPlan(config.plan.map { schedule in
            HeatingPlan.Schedule(weekdays: schedule.weekdays.compactMap(Time.Weekday.init(wireName:)),
                                 switchPoints: schedule.switchPoints.map { SwitchPoint(hour: $0.hour, minute: $0.minute, targetInC: $0.targetInC) })
        })
        self.init(roomID: RoomID(id),
                  name: config.name,
                  radiators: radiators,
                  roomSensors: sensors,
                  timeZone: TimeZone(identifier: config.homeTimeZone) ?? HeatingRoomSources.defaultTimeZone,
                  plan: plan,
                  followsFireplace: config.followsFireplace,
                  contacts: contacts)
        shortName = config.shortName
    }
}

extension ActionLogItem {
    /// `nil` for a command whose ids do not parse or whose key this client does not know. A reason this client does not
    /// know leaves the command without one, so no event is built from it.
    init?(_ command: Components.Schemas.JournalCommand) {
        guard let id = UUID(uuidString: command.id), let key = PropertyKey(command.key),
              let status = ActionLogItem.Status(rawValue: command.status) else { return nil }
        self.init(id: id,
                  timestamp: command.timestamp,
                  key: key,
                  actionName: command.actionName,
                  detailDescription: command.detail ?? "",
                  status: status,
                  runId: command.runId.flatMap(UUID.init(uuidString:)),
                  reason: HeatingWriteReason(rawValue: command.reason),
                  value: command.value)
    }
}
