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
            // A token string belongs to one installation of the app: a row of another device name that holds it is the
            // name the app had before a reinstall, and would get a second start on the same phone.
            try await DeviceToken
                .query(on: request.db)
                .filter(\.$tokenType == token.tokenType.rawValue)
                .filter(\.$tokenString == token.tokenString)
                .filter(\.$deviceName != token.deviceName)
                .delete()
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
            // The activity may have started while the end of its type went out: end it now instead of keeping a dead token.
            let stored = try await DeviceToken
                .query(on: request.db)
                .filter(\.$deviceName == token.deviceName)
                .filter(\.$tokenType == token.tokenType.rawValue)
                .filter(\.$activityType == activityType)
                .all()
                .first
            if let stored {
                await request.application.pushService?.liveActivityUpdateTokenRegistered(stored)
            }
            return .ok
        }
    }

    func deleteLiveActivityUpdateToken(_ input: Operations.DeleteLiveActivityUpdateToken.Input) async throws -> Operations.DeleteLiveActivityUpdateToken.Output {
        try await DeviceToken
            .query(on: request.db)
            .filter(\.$tokenType == "liveActivityUpdate")
            .filter(\.$tokenString == input.path.tokenString)
            .delete()
        request.logger.info("Deleted a liveActivityUpdate token on the device's request")
        return .ok(.init())
    }

    func syncLiveActivityUpdateTokens(_ input: Operations.SyncLiveActivityUpdateTokens.Input) async throws -> Operations.SyncLiveActivityUpdateTokens.Output {
        guard case let .json(body) = input.body else { throw Abort(.badRequest) }
        let deleted = try await PushNotifcationService.syncLiveActivityUpdateTokens(on: request.db,
                                                                                    deviceName: body.deviceName,
                                                                                    activityType: body.activityType,
                                                                                    reportedTokens: body.tokenStrings)
        await request.application.pushService?.liveActivityTokensSynced(deviceName: body.deviceName, activityType: body.activityType)
        return .ok(.init(body: .json(.init(deletedCount: deleted))))
    }

    // MARK: - /windowopenstates
    /// Deliberate exception to the generic-read direction (`CLAUDE.md`, "API direction"):
    /// same content as the window Live Activity pushes, so the server computes it.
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
                                           unit: ValueDescriptor.descriptor(for: type).unit?.symbol,
                                           value: .init(change.value),
                                           changed: change.changed,
                                           origin: item.origin.rawValue,
                                           timestamp: item.timestamp))))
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

    /// Deliberate exception to the generic-read direction (`CLAUDE.md`, "API direction"): `asksAt` and `endsAt`
    /// come from the Fireplace constants `FireplaceTimeout` uses for the push and the switch-off.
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

    /// The answer "Nein" to the fireplace reminder: no state changes, the reminder's Live Activity ends on every device.
    func dismissFireplaceReminder(_ input: Operations.DismissFireplaceReminder.Input) async throws -> Operations.DismissFireplaceReminder.Output {
        let roomID = RoomID(try Self.id(input.path.roomId, named: "room"))
        let levels = await request.application.functionDirectory.levels()
        guard try await fireplaceRooms().contains(where: { levels.roomID(home: $0.home, room: $0.room) == roomID }) else {
            return .notFound(.init())
        }
        try await request.application.commandPort.endFireplaceReminder()
        return .noContent(.init())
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
