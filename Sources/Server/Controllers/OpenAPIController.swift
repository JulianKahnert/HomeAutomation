//
//  OpenAPIController.swift
//  HomeAutomationServer
//
//  Created by Julian Kahnert on 14.02.25.
//

import Dependencies
import Fluent
import HAApplicationLayer
import HAImplementations
import HAModels
import OpenAPIRuntime
import Vapor

struct OpenAPIController: APIProtocol {
    @Dependency(\.request) var request

    /// Largest page size any list endpoint hands to the database. Mirrors the `maximum: 1000`
    /// declared on the `limit` parameters in `openapi.yaml`.
    static let maxLimit = 1000
    static let defaultLimit = 100

    /// Enforces the `minimum`/`maximum` bounds from `openapi.yaml` server-side.
    ///
    /// swift-openapi-generator parses `limit` but does not validate its declared bounds, so
    /// without this a caller can pass `limit=2000000000` and have Fluent load a whole table
    /// into memory, or `limit=0`/negative values and produce an invalid SQL `LIMIT`.
    static func clampedLimit(_ requested: Int?, default defaultValue: Int = Self.defaultLimit) -> Int {
        min(max(requested ?? defaultValue, 1), maxLimit)
    }

    /// The cursor for the next history page. An item before `startDate` is the `includePrevious` item,
    /// which only the last page carries, so no page follows it (it would attach the same item again).
    static func nextHistoryCursor(lastTimestamp: Date?, startDate: Date?) -> Date? {
        guard let lastTimestamp else { return nil }
        if let startDate, lastTimestamp < startDate { return nil }
        return lastTimestamp
    }

    // MARK: - /config/automations

    func getAutomations(_ input: Operations.GetAutomations.Input) async throws -> Operations.GetAutomations.Output {
        let lastRuns = try await request.application.journalReader.latestRunPerAutomation()
        let directory = request.application.functionDirectory
        var automations: [Components.Schemas.Automation] = []
        for tmp in try await request.application.configReader.load().automations.map(\.automation) {
            // The queries of the automation as the properties that answer them now.
            var properties: [Components.Schemas.AutomationProperty] = []
            var seen = Set<String>()
            for query in tmp.involvedQueries {
                for entry in await directory.entries(matching: query) {
                    // A property that hangs on no function cannot be opened in the app.
                    guard let functionId = entry.key.function else { continue }
                    let property = Components.Schemas.AutomationProperty(functionId: functionId.raw.uuidString,
                                                                         deviceId: entry.deviceID?.raw.uuidString,
                                                                         deviceName: entry.place.deviceLabel ?? "",
                                                                         roomName: entry.place.room?.name ?? "",
                                                                         homeName: entry.place.home.name,
                                                                         valueKind: entry.type.rawValue)
                    if seen.insert("\(property.functionId)/\(property.valueKind)").inserted { properties.append(property) }
                }
            }
            automations.append(
                Components.Schemas.Automation(name: tmp.name,
                                              isActive: tmp.isActive,
                                              // a run that is recorded and not finished; a restart marks the leftovers interrupted
                                              isRunning: lastRuns[tmp.name]?.outcome == .running,
                                              _type: String(describing: type(of: tmp)),
                                              recordsRuns: tmp.recordsRuns,
                                              lastRun: lastRuns[tmp.name].map(Components.Schemas.AutomationRun.init),
                                              properties: properties))
        }
        return .ok(.init(body: .json(automations)))
    }

    func getAutomationRuns(_ input: Operations.GetAutomationRuns.Input) async throws -> Operations.GetAutomationRuns.Output {
        let runs = try await request.application.journalReader.runs(for: input.path.name,
                                                                              startDate: input.query.startDate,
                                                                              endDate: input.query.endDate,
                                                                              limit: Self.clampedLimit(input.query.limit))
        return .ok(.init(body: .json(runs.map(Components.Schemas.AutomationRun.init))))
    }

    func getRecentRuns(_ input: Operations.GetRecentRuns.Input) async throws -> Operations.GetRecentRuns.Output {
        let runs = try await request.application.journalReader.latestRuns(since: input.query.since,
                                                                                    limit: Self.clampedLimit(input.query.limit))
        return .ok(.init(body: .json(runs.map(Components.Schemas.AutomationRun.init))))
    }

    func activateAutomation(_ input: Operations.ActivateAutomation.Input) async throws -> Operations.ActivateAutomation.Output {
        guard let name = request.parameters.get("name"),
              !name.isEmpty else {
            throw Abort(.notFound, reason: "Automation name not provided")
        }

        try await request.application.commandPort.setAutomationActive(name: name, to: true)
        return .ok
    }

    func deactivateAutomation(_ input: Operations.DeactivateAutomation.Input) async throws -> Operations.DeactivateAutomation.Output {
        guard let name = request.parameters.get("name"),
              !name.isEmpty else {
            throw Abort(.notFound, reason: "Automation name not provided")
        }

        try await request.application.commandPort.setAutomationActive(name: name, to: false)
        return .ok
    }

    func stopAutomation(_ input: Operations.StopAutomation.Input) async throws -> Operations.StopAutomation.Output {
        guard let name = request.parameters.get("name"),
              !name.isEmpty else {
            throw Abort(.notFound, reason: "Automation name not provided")
        }

        try await request.application.commandPort.stopAutomation(name: name)
        return .ok
    }

    // MARK: - /pushdevices

    func registerPushDevice(_ input: Operations.RegisterPushDevice.Input) async throws -> Operations.RegisterPushDevice.Output {
       guard case let .json(token) = input.body else {
            throw Abort(.badRequest, reason: "Invalid JSON body")
        }
        request.logger.info("Adding/updating push device token: \(token.tokenType.rawValue)")

        switch token.tokenType {
        case .pushNotification:
            assert(token.activityType == nil, "For pushNotification, activityType should be nil")

            // upsert: update existing token or create new one
            let existingQuery = DeviceToken
                .query(on: request.db)
                .filter(\.$deviceName == token.deviceName)
                .filter(\.$tokenType == token.tokenType.rawValue)
            if let existing = try await existingQuery.first() {
                existing.tokenString = token.tokenString
                try await existing.save(on: request.db)
                request.logger.info("Updated existing \(token.tokenType.rawValue) token for \(token.deviceName)")
            } else {
                let newPushDevice = DeviceToken(deviceName: token.deviceName,
                                                tokenString: token.tokenString,
                                                tokenType: token.tokenType.rawValue,
                                                activityType: nil)
                try await newPushDevice.save(on: request.db)
                request.logger.info("Created new \(token.tokenType.rawValue) token for \(token.deviceName)")
            }
            return .ok

        case .liveActivityStart:
            // One push-to-start token per device and activity type; an app that names no type registers the window's.
            let activityType = token.activityType ?? WindowContentState.activityTypeName
            let existing = try await DeviceToken
                .query(on: request.db)
                .filter(\.$deviceName == token.deviceName)
                .filter(\.$tokenType == token.tokenType.rawValue)
                .all()
                .first { $0.startActivityType == activityType }
            if let existing {
                existing.tokenString = token.tokenString
                existing.activityType = activityType
                try await existing.save(on: request.db)
                request.logger.info("Updated existing liveActivityStart token for \(token.deviceName) (activity: \(activityType))")
            } else {
                let newPushDevice = DeviceToken(deviceName: token.deviceName,
                                                tokenString: token.tokenString,
                                                tokenType: token.tokenType.rawValue,
                                                activityType: activityType)
                try await newPushDevice.save(on: request.db)
                request.logger.info("Created new liveActivityStart token for \(token.deviceName) (activity: \(activityType))")
            }
            return .ok

        case .liveActivityUpdate:
            guard let activityType = token.activityType else {
                throw Abort(.badRequest, reason: "Token of type liveActivityUpdate must contain activityType")
            }

            // upsert: update existing token or create new one
            let existingQuery = DeviceToken
                .query(on: request.db)
                .filter(\.$deviceName == token.deviceName)
                .filter(\.$tokenType == token.tokenType.rawValue)
                .filter(\.$activityType == activityType)
            if let existing = try await existingQuery.first() {
                existing.tokenString = token.tokenString
                try await existing.save(on: request.db)
                request.logger.info("Updated existing liveActivityUpdate token for \(token.deviceName) (activity: \(activityType))")
            } else {
                let newPushDevice = DeviceToken(deviceName: token.deviceName,
                                                tokenString: token.tokenString,
                                                tokenType: token.tokenType.rawValue,
                                                activityType: activityType)
                try await newPushDevice.save(on: request.db)
                request.logger.info("Created new liveActivityUpdate token for \(token.deviceName) (activity: \(activityType))")
            }
            return .ok
        }
    }

    // MARK: - /windowopenstates
    func getWindowStates(_ input: Operations.GetWindowStates.Input) async throws -> Operations.GetWindowStates.Output {
        let contentState = try await request.application.storageReader.windowContentState(directory: request.application.functionDirectory)
        let windows = contentState.windows.map { window in
            Components.Schemas.WindowState(id: window.id,
                                           name: window.name,
                                           room: window.room,
                                           openedIsoTimeStamp: window.opened.ISO8601Format(),
                                           closeByIsoTimeStamp: window.closeBy.ISO8601Format(),
                                           isOverdue: window.isOverdue)
        }

        return .ok(.init(body: .json(.init(windowStates: windows,
                                           openCount: contentState.openCount,
                                           overdueCount: contentState.overdueCount,
                                           outdoorTemperature: contentState.outdoorTemperature,
                                           staleDateIsoTimeStamp: contentState.staleDate?.ISO8601Format()))))
    }

    // MARK: - /entities/state

    func setEntityState(_ input: Operations.SetEntityState.Input) async throws -> Operations.SetEntityState.Output {
        guard case .json(let body) = input.body else { throw Abort(.badRequest) }
        guard let key = PropertyKey(body.key) else { return .badRequest }
        let type = key.type

        // Only a server-owned property of a kind the descriptor lets the app set; any other one stays unchanged.
        guard key.isServerOwned, ValueDescriptor.descriptor(for: type).isSettableFromApp else { return .forbidden }
        let value = Value(body.value)
        let change: StateChange
        do {
            change = try await request.application.commandPort.setState(key, value: value)
        } catch ReportError.valueDoesNotFit {
            return .badRequest
        }
        let item = change.item
        return .ok(.init(body: .json(.init(key: .init(key),
                                           valueKind: type.rawValue,
                                           value: .init(change.value),
                                           changed: change.changed,
                                           origin: item.origin.rawValue,
                                           timestamp: item.timestamp))))
    }

    // MARK: - /entities/history (the history of one property by its key)

    func getEntityHistory(_ input: Operations.GetEntityHistory.Input) async throws -> Operations.GetEntityHistory.Output {
        guard let characteristicType = CharacteristicsType(rawValue: input.query.characteristicType) else {
            throw Abort(.badRequest, reason: "Invalid characteristic type: \(input.query.characteristicType)")
        }
        guard let level = PropertyOwner.Level(rawValue: input.query.level.rawValue), let id = UUID(uuidString: input.query.id) else {
            throw Abort(.badRequest, reason: "Invalid property owner")
        }
        let key = PropertyKey(owner: PropertyOwner(level: level, id: id), type: characteristicType)

        let startDate = input.query.startDate
        let endDate = input.query.endDate
        let cursor = input.query.cursor
        let limit = Self.clampedLimit(input.query.limit)

        let historyItems = try await request.application.storageReader.getHistory(
            for: key,
            startDate: startDate,
            endDate: endDate,
            cursor: cursor,
            limit: limit,
            includePrevious: input.query.includePrevious ?? false
        )
        var schemaItems = historyItems.map(Components.Schemas.EntityHistoryItem.init)

        // The last report is stored with the entity and belongs to the newest change only.
        if cursor == nil, !schemaItems.isEmpty, let current = try await request.application.storageReader.getCurrent(key),
           let lastReport = current.lastReport,
           abs(current.timestamp.timeIntervalSince(schemaItems[0].timestamp)) < 1 {
            schemaItems[0].lastReport = lastReport
        }

        let nextCursor = Self.nextHistoryCursor(lastTimestamp: schemaItems.last?.timestamp, startDate: startDate)

        let response = Components.Schemas.EntityHistoryResponse(
            items: schemaItems,
            nextCursor: nextCursor
        )

        return .ok(.init(body: .json(response)))
    }

    func getHeatingOverview(_ input: Operations.GetHeatingOverview.Input) async throws -> Operations.GetHeatingOverview.Output {
        var rooms: [HeatingRoomSources] = []
        for room in try await heatingRooms() {
            if let sources = await heatingSources(of: room) { rooms.append(sources) }
        }
        let overview = try await HeatingOverviewBuilder(detail: heatingDetailBuilder()).overview(for: rooms)
        return .ok(.init(body: .json(.init(overview))))
    }

    func getHeatingRoom(_ input: Operations.GetHeatingRoom.Input) async throws -> Operations.GetHeatingRoom.Output {
        guard let range = HeatingRange(rawValue: input.query.range ?? HeatingRange.day.rawValue) else {
            return .badRequest(.init())
        }
        let roomID = RoomID(try Self.id(input.path.roomId, named: "room"))
        for room in try await heatingRooms() {
            guard let sources = await heatingSources(of: room), sources.roomID == roomID else { continue }
            let detail = try await heatingDetailBuilder().detail(for: sources, range: range)
            return .ok(.init(body: .json(.init(detail))))
        }
        return .notFound(.init())
    }

    /// The heating automations of the deployed configuration.
    private func heatingRooms() async throws -> [RoomHeating] {
        try await request.application.configReader.load().automations.compactMap { $0.automation as? RoomHeating }
    }

    /// The room's queries as the properties that answer them now; `nil` while the directory does not know the room.
    private func heatingSources(of room: RoomHeating) async -> HeatingRoomSources? {
        let directory = request.application.functionDirectory
        guard let roomID = await directory.levels().roomID(home: room.home, room: room.room) else { return nil }
        return await room.heatingSources(roomID: roomID, directory: directory)
    }

    /// Both heating endpoints cut the days by the local clock of the house, Europe/Berlin.
    private func heatingDetailBuilder() -> HeatingRoomDetailBuilder {
        let storage = request.application.storageReader
        return HeatingRoomDetailBuilder(storage: storage,
                                        journal: request.application.journalReader,
                                        lastReport: { await storage.currentOrNil($0)?.lastReport },
                                        calendar: HeatingOverviewBuilder.berlin)
    }

    // MARK: - /heating/fireplaces

    /// The fireplace rooms the deployed configuration names (a `FireplaceTimeout`, a `FireplaceReminder` or a fireplace
    /// contact of a room), each once, in a stable order.
    private func fireplaceRooms() async throws -> [FireplaceRoom] {
        var rooms: [FireplaceRoom] = []
        for entry in try await request.application.configReader.load().automations {
            var found: [FireplaceRoom] = []
            if let timeout = entry.automation as? FireplaceTimeout { found.append(timeout.room) }
            if let reminder = entry.automation as? FireplaceReminder { found.append(reminder.room) }
            if let heating = entry.automation as? RoomHeating {
                for case .fireplace(let room, _) in heating.contacts { found.append(room) }
            }
            for room in found where !rooms.contains(room) { rooms.append(room) }
        }
        return rooms.sorted { ($0.home.name, $0.room.name) < ($1.home.name, $1.room.name) }
    }

    func getFireplaces(_ input: Operations.GetFireplaces.Input) async throws -> Operations.GetFireplaces.Output {
        let levels = await request.application.functionDirectory.levels()
        let states = try await Fireplace.states(from: request.application.storageReader)
        var fireplaces: [Components.Schemas.Fireplace] = []
        for room in try await fireplaceRooms() {
            guard let id = levels.roomID(home: room.home, room: room.room) else { continue }
            fireplaces.append(.init(room, id: id, state: states[id] ?? .off))
        }
        return .ok(.init(body: .json(fireplaces)))
    }

    /// The answer to "Ist der Kamin noch an?": "Nein" switches the fireplace off, "Ja" sets the next question
    /// `Fireplace.maxDuration` ahead. Both go through the core with origin `app`; `FireplaceTimeout` hears the change
    /// and ends the question's Live Activity on every device.
    func answerFireplaceQuestion(_ input: Operations.AnswerFireplaceQuestion.Input) async throws -> Operations.AnswerFireplaceQuestion.Output {
        guard case .json(let body) = input.body else { throw Abort(.badRequest) }
        let roomID = RoomID(try Self.id(input.path.roomId, named: "room"))
        let levels = await request.application.functionDirectory.levels()
        guard let room = try await fireplaceRooms().first(where: { levels.roomID(home: $0.home, room: $0.room) == roomID }) else {
            return .notFound(.init())
        }
        let commandPort = request.application.commandPort
        let stateKey = PropertyKey(room: roomID, type: .fireplaceState)
        guard body.stillOn else {
            _ = try await commandPort.setState(stateKey, value: .bool(false))
            return .ok(.init(body: .json(.init(room, id: roomID, state: .off))))
        }

        // The reads come from the database, which may lag the core by the persist delay; a fireplace switched on
        // a moment ago therefore reads off here and "Ja" has nothing to extend.
        let storage = request.application.storageReader
        let fireplace = try await storage.getCurrent(stateKey)
        guard Fireplace.state(of: fireplace).isOn else {
            return .ok(.init(body: .json(.init(room, id: roomID, state: .off))))
        }
        let next = Deadline.running(until: Date().addingTimeInterval(Fireplace.maxDuration))
        let change = try await commandPort.setState(PropertyKey(room: roomID, type: .fireplaceQuestion), value: .text(next.text))
        return .ok(.init(body: .json(.init(room, id: roomID, state: Fireplace.state(of: fireplace, question: change.item)))))
    }
}

extension Components.Schemas.Fireplace {
    init(_ room: FireplaceRoom, id: RoomID, state: FireplaceState) {
        self.init(roomId: id.raw.uuidString,
                  roomName: room.room.name,
                  homeName: room.home.name,
                  isOn: state.isOn,
                  since: state.since,
                  asksAt: state.asksAt,
                  isAsking: state.isAsking,
                  endsAt: state.endsAt)
    }
}

extension Components.Schemas.PropertyKey {
    init(_ key: PropertyKey) {
        self.init(level: .init(rawValue: key.owner.level.rawValue) ?? .function, id: key.owner.rawID.uuidString, characteristicType: key.type.rawValue)
    }
}

extension PropertyKey {
    /// The key a request names; `nil` for an id that is no UUID or a type this server does not know.
    init?(_ payload: Components.Schemas.PropertyKey) {
        guard let level = PropertyOwner.Level(rawValue: payload.level.rawValue), let id = UUID(uuidString: payload.id),
              let type = CharacteristicsType(rawValue: payload.characteristicType) else { return nil }
        self.init(owner: PropertyOwner(level: level, id: id), type: type)
    }
}

extension Components.Schemas.AutomationRun {
    init(_ run: AutomationRun) {
        self.init(id: run.id.uuidString,
                  automationName: run.automationName,
                  startedAt: run.startedAt,
                  endedAt: run.endedAt,
                  trigger: .init(kind: .init(rawValue: run.trigger.kind.rawValue) ?? .entityChange,
                                 key: run.trigger.key.map(Components.Schemas.PropertyKey.init),
                                 summary: run.trigger.summary),
                  outcome: .init(rawValue: run.outcome.rawValue) ?? .failed,
                  errorDescription: run.errorDescription)
    }
}

extension Components.Schemas.EntityHistoryItem {
    init(_ item: EntityStorageItem) {
        self.init(valueKind: item.kind?.rawValue,
                  value: item.value.map { .init($0) },
                  timestamp: item.timestamp,
                  origin: item.origin.rawValue,
                  lastReport: item.lastReport)
    }
}

extension Components.Schemas.Value {
    init(_ value: Value) {
        switch value {
        case .bool(let bool): self = .case1(bool)
        case .number(let number): self = .case2(number)
        case .text(let text): self = .case3(text)
        }
    }
}

extension Value {
    init(_ payload: Components.Schemas.Value) {
        switch payload {
        case .case1(let bool): self = .bool(bool)
        case .case2(let number): self = .number(number)
        case .case3(let text): self = .text(text)
        }
    }
}

extension Components.Schemas.HeatingIstSource {
    init(_ source: HeatingIstSource) {
        switch source {
        case .roomSensor(let name): self.init(kind: .roomSensor, names: [name])
        case .thermostats(let names): self.init(kind: .thermostats, names: names)
        }
    }
}

extension Components.Schemas.HeatingOverview {
    init(_ overview: HeatingOverview) {
        self.init(rooms: overview.rooms.map {
            .init(roomId: $0.roomID.raw.uuidString,
                  name: $0.name,
                  shortName: $0.shortName,
                  ist: $0.ist,
                  sollPlan: $0.sollPlan,
                  delta: $0.delta,
                  istSource: .init($0.istSource),
                  followsFireplace: $0.followsFireplace)
        }, heatmap: overview.heatmap.map {
            .init(roomId: $0.roomID.raw.uuidString, day: $0.day, segment: $0.segment, delta: $0.delta)
        })
    }
}

extension Components.Schemas.HeatingRoomDetail {
    init(_ detail: HeatingRoomDetail) {
        let source = Components.Schemas.HeatingIstSource(detail.istSource)
        self.init(roomId: detail.roomID.raw.uuidString,
                  name: detail.name,
                  range: detail.range.rawValue,
                  istSource: source,
                  radiators: detail.radiators,
                  samples: detail.samples.map { .init(date: $0.date, ist: $0.ist, sollPlan: $0.sollPlan, valves: $0.valves) },
                  lastIst: detail.lastIst,
                  events: detail.events.map { .init(source: $0.source.rawValue, title: $0.title, reason: $0.reason, start: $0.start, end: $0.end, pin: $0.pin) })
    }
}
