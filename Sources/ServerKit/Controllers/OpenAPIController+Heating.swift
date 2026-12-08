//
//  OpenAPIController+Heating.swift
//  HomeAutomationServer
//

import Foundation
import HAImplementations
import HAModels
import Vapor

/// The heating configuration and the executed commands: what the app needs besides `POST /history/query` to build the
/// overview and the room detail itself (`CLAUDE.md`, "API direction").
extension OpenAPIController {
    // MARK: - GET /heating/rooms

    func getHeatingRooms(_ input: Operations.GetHeatingRooms.Input) async throws -> Operations.GetHeatingRooms.Output {
        let directory = request.application.functionDirectory
        let config = try await request.application.configReader.load()
        let homes = config.homes
        let levels = await directory.levels()
        var rooms: [Components.Schemas.HeatingRoomConfig] = []
        for room in config.automations.compactMap({ $0.automation as? RoomHeating }) {
            // A room the directory does not know yet has no keys to name.
            guard let roomID = levels.roomID(home: room.home, room: room.room) else { continue }
            let timeZone = homes.first { $0.home == room.home }?.resolvedTimeZone ?? HeatingRoomSources.defaultTimeZone
            rooms.append(.init(await room.heatingSources(roomID: roomID, directory: directory, timeZone: timeZone)))
        }
        // The weak `ETag` and the 304 come from `ConditionalGetMiddleware`: the generator percent-encodes header values.
        return .ok(.init(body: .json(rooms)))
    }

    // MARK: - GET /journal/commands

    func getJournalCommands(_ input: Operations.GetJournalCommands.Input) async throws -> Operations.GetJournalCommands.Output {
        let query = input.query
        var functions = Set<FunctionID>()
        for text in query.function ?? [] {
            guard let id = UUID(uuidString: text) else { return .badRequest(.init(body: .json(.init(_type: "invalidFunction", title: "Bad request", detail: "No UUID: \(text)")))) }
            functions.insert(FunctionID(id))
        }
        var cursor: CommandCursor?
        if let text = query.cursor {
            guard let parsed = CommandCursor(text) else { return .badRequest(.init(body: .json(.init(_type: "invalidCursor", title: "Bad request", detail: "The cursor is not one this server wrote")))) }
            cursor = parsed
        }
        let end = query.end ?? Date()
        guard end >= query.start else { return Self.journalProblem("invalidRange", "end lies before start") }
        guard end.timeIntervalSince(query.start) <= Self.maxHistoryRange else { return Self.journalProblem("rangeTooLong", "The range is longer than 366 days") }
        let limit = Self.clampedLimit(query.limit)
        guard !functions.isEmpty else { return .ok(.init(body: .json(.init(commands: [])))) }
        // One more than the page tells whether another follows.
        let found = try await request.application.journalReader.heatingWritesPage(functions: functions,
                                                                                  start: query.start,
                                                                                  end: end,
                                                                                  after: cursor.map { ($0.timestamp, $0.id) },
                                                                                  limit: limit + 1)
        let page = Array(found.prefix(limit))
        let next = found.count > limit ? page.last.map { CommandCursor(timestamp: $0.timestamp, id: $0.id).text } : nil
        return .ok(.init(body: .json(.init(commands: page.map(Components.Schemas.JournalCommand.init), nextCursor: next))))
    }

    private static func journalProblem(_ type: String, _ detail: String) -> Operations.GetJournalCommands.Output {
        .badRequest(.init(body: .json(.init(_type: type, title: "Bad request", detail: detail))))
    }
}

/// Where a page of commands continues: after this command in the order of time, then id.
struct CommandCursor: Equatable {
    var timestamp: Date
    var id: UUID

    init(timestamp: Date, id: UUID) {
        self.timestamp = Date(timeIntervalSince1970: (timestamp.timeIntervalSince1970 * 1_000_000).rounded() / 1_000_000)
        self.id = id
    }

    init?(_ text: String) {
        guard let data = Data(base64Encoded: text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + String(repeating: "=", count: (4 - text.count % 4) % 4)),
              let plain = String(data: data, encoding: .utf8) else { return nil }
        let parts = plain.split(separator: ".")
        guard parts.count == 3, parts[0] == "j1", let micros = Int64(parts[1]), let id = UUID(uuidString: String(parts[2])) else { return nil }
        self.init(timestamp: Date(timeIntervalSince1970: Double(micros) / 1_000_000), id: id)
    }

    var text: String {
        let plain = "j1.\(Int64((timestamp.timeIntervalSince1970 * 1_000_000).rounded())).\(id.uuidString)"
        return Data(plain.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

extension Components.Schemas.JournalCommand {
    init(_ command: ActionLogItem) {
        self.init(id: command.id.uuidString,
                  timestamp: command.timestamp,
                  key: .init(command.key),
                  actionName: command.actionName,
                  value: command.value,
                  reason: command.reason?.rawValue ?? "",
                  status: command.status.rawValue,
                  runId: command.runId?.uuidString,
                  detail: command.detailDescription)
    }
}

extension Components.Schemas.HeatingRoomConfig {
    init(_ room: HeatingRoomSources) {
        self.init(roomId: room.roomID.raw.uuidString,
                  name: room.name,
                  shortName: room.shortName ?? HeatingOverviewBuilder.shortName(room.name),
                  homeTimeZone: room.timeZone.identifier,
                  plan: (room.plan?.schedules ?? []).map { schedule in
                      .init(weekdays: schedule.weekdays.map(\.wireName),
                            switchPoints: schedule.switchPoints.map { .init(hour: $0.hour, minute: $0.minute, targetInC: $0.targetInC) })
                  },
                  planTargetKey: .init(room.planTargetKey),
                  radiators: room.radiators.map { radiator in
                      .init(name: radiator.name,
                            temperatureKey: .init(radiator.temperatureKey),
                            valvePositionKey: .init(radiator.valvePositionKey),
                            targetTemperatureKey: radiator.targetTemperatureKey.map(Components.Schemas.PropertyKeyRef.init),
                            functions: radiator.functions.map(\.raw.uuidString).sorted())
                  },
                  roomSensors: room.roomSensors.map { .init(name: $0.name, key: .init($0.key)) },
                  contacts: room.contacts.map { .init(kind: $0.source.rawValue, name: $0.name, key: .init($0.key)) },
                  followsFireplace: room.followsFireplace,
                  journalFunctions: room.journalFunctions.map(\.raw.uuidString).sorted())
    }
}
