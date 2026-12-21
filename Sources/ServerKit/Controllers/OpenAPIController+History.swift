//
//  OpenAPIController+History.swift
//  HomeAutomationServer
//

import Foundation
import HAModels
import Vapor

/// The generic reads of stored data: the history of properties by key, the directory of properties and the homes
/// (`CLAUDE.md`, "API direction").
extension OpenAPIController {
    static let maxHistoryKeys = 100
    static let maxHistoryRange: TimeInterval = 366 * 24 * 3_600
    /// Keys read at the same time before their entries are charged to the budget; bounds the rows read beyond it.
    static let historyBudgetChunk = 8
    static let defaultLimitPerKey = 5_000
    static let maxLimitPerKey = 20_000
    /// One hour to 31 days.
    static let sampleSecondsRange = 3_600...2_678_400

    // MARK: - POST /history/query

    func queryHistory(_ input: Operations.QueryHistory.Input) async throws -> Operations.QueryHistory.Output {
        guard case .json(let body) = input.body else { return Self.problem("invalidBody", "The body is no JSON") }
        guard !body.keys.isEmpty, body.keys.count <= Self.maxHistoryKeys else {
            return Self.problem("invalidKeys", "Ask for 1 to \(Self.maxHistoryKeys) keys, not \(body.keys.count)")
        }
        let end = body.end ?? Date()
        guard end >= body.start else { return Self.problem("invalidRange", "end lies before start") }
        guard end.timeIntervalSince(body.start) <= Self.maxHistoryRange else {
            return Self.problem("rangeTooLong", "The range is longer than 366 days")
        }
        guard body.sampleSeconds.map(Self.sampleSecondsRange.contains) ?? true else {
            return Self.problem("invalidSampleSeconds", "sampleSeconds is \(Self.sampleSecondsRange.lowerBound) to \(Self.sampleSecondsRange.upperBound)")
        }
        let limit = min(max(body.limitPerKey ?? Self.defaultLimitPerKey, 1), Self.maxLimitPerKey)
        let includeOrigin = body.includeOrigin ?? false
        // Per key: the answer when the reference alone decides it, else the key to read.
        var results = [Components.Schemas.HistoryResult?](repeating: nil, count: body.keys.count)
        var requests: [HistoryPageRequest] = []
        var requestIndices: [Int] = []
        for (index, keyRef) in body.keys.enumerated() {
            guard let level = PropertyOwner.Level(rawValue: keyRef.level), let id = UUID(uuidString: keyRef.id) else {
                results[index] = .init(key: keyRef, status: "invalidKey", entries: [])
                continue
            }
            guard keyRef.name.map({ $0.count <= PropertyKey.maxNameLength }) ?? true else {
                results[index] = .init(key: keyRef, status: "invalidKey", entries: [])
                continue
            }
            guard let type = CharacteristicsType(rawValue: keyRef.characteristicType) else {
                results[index] = .init(key: keyRef, status: "unknownKey", entries: [])
                continue
            }
            var cursor: HistoryCursor?
            if let text = body.cursors?.first(where: { $0.key == keyRef })?.cursor, text != HistoryCursor.notStartedText {
                guard let parsed = HistoryCursor(text) else { return Self.problem("invalidCursor", "The cursor of a key is not one this server wrote") }
                cursor = parsed
            }
            requests.append(HistoryPageRequest(key: PropertyKey(owner: PropertyOwner(level: level, id: id), type: type, name: keyRef.name), cursor: cursor))
            requestIndices.append(index)
        }
        // The entry budget is spent in request order: the keys are read in chunks (concurrent inside a chunk), each key with
        // at most min(limitPerKey, budget left) entries, and the entries of a chunk are charged to the budget one key after
        // the other, so what a key gets never depends on which read finished first. A key cut by the budget is `truncated`
        // with a cursor like one cut by limitPerKey; once the budget is spent the remaining keys come back `truncated`
        // without entries and with their own cursor (or the not-started cursor), so the next request starts them.
        var budget = request.application.historyEntryBudget
        let store = request.application.historyStore
        for chunkStart in stride(from: 0, to: requests.count, by: Self.historyBudgetChunk) {
            let chunk = Array(requests[chunkStart..<min(chunkStart + Self.historyBudgetChunk, requests.count)])
            guard budget > 0 else {
                for (offset, pending) in chunk.enumerated() {
                    let index = requestIndices[chunkStart + offset]
                    results[index] = Self.notStarted(body.keys[index], pending)
                }
                continue
            }
            let pages = try await store.historyPages(for: chunk,
                                                     start: body.start,
                                                     end: end,
                                                     limit: min(limit, budget),
                                                     sampleSeconds: body.sampleSeconds,
                                                     includePrevious: body.includePrevious ?? true)
            for (offset, pending) in chunk.enumerated() {
                let index = requestIndices[chunkStart + offset]
                let keyRef = body.keys[index]
                guard var page = pages[offset] else {
                    results[index] = .init(key: keyRef, status: "unknownKey", entries: [])
                    continue
                }
                guard budget > 0 else {
                    // Read in the same chunk but out of budget: nothing of it is served, so it starts again next request.
                    results[index] = Self.notStarted(keyRef, pending)
                    continue
                }
                if page.changes.count >= budget {
                    // Cut by the budget: whatever lies beyond the last kept entry is for the next request.
                    if page.changes.count > budget || page.hasMore { page.hasMore = true; page.previous = nil }
                    page.changes = Array(page.changes.prefix(budget))
                }
                budget -= page.changes.count
                results[index] = Self.historyResult(of: keyRef, type: pending.key.type, page: page, includeOrigin: includeOrigin)
            }
        }
        return .ok(.init(body: .json(.init(results: results.compactMap { $0 }))))
    }

    /// A key the budget did not reach: no entries, and the cursor it was sent (or the not-started one) to continue.
    private static func notStarted(_ keyRef: Components.Schemas.PropertyKeyRef, _ pending: HistoryPageRequest) -> Components.Schemas.HistoryResult {
        .init(key: keyRef,
              status: "truncated",
              valueKind: pending.key.type.rawValue,
              unit: ValueDescriptor.descriptor(for: pending.key.type).unit?.symbol,
              entries: [],
              nextCursor: pending.cursor?.text ?? HistoryCursor.notStartedText)
    }

    private static func problem(_ type: String, _ detail: String) -> Operations.QueryHistory.Output {
        .badRequest(.init(body: .json(.init(_type: type, title: "Bad request", detail: detail))))
    }

    static func historyResult(of keyRef: Components.Schemas.PropertyKeyRef,
                              type: CharacteristicsType,
                              page: StoredHistoryPage,
                              includeOrigin: Bool) -> Components.Schemas.HistoryResult {
        func entry(_ change: PropertyChange) -> Components.Schemas.HistoryEntry {
            .init(change, origin: includeOrigin)
        }
        return .init(key: keyRef,
                     status: page.hasMore ? "truncated" : "ok",
                     valueKind: type.rawValue,
                     unit: ValueDescriptor.descriptor(for: type).unit?.symbol,
                     lastReport: page.lastReport,
                     previous: page.previous.map(entry),
                     entries: page.changes.map(entry),
                     nextCursor: page.hasMore ? page.changes.last.map { HistoryCursor($0).text } : nil)
    }

    // MARK: - GET /properties

    func getProperties(_ input: Operations.GetProperties.Input) async throws -> Operations.GetProperties.Output {
        let query = input.query
        let level: PropertyOwner.Level?
        if let text = query.level {
            guard let parsed = PropertyOwner.Level(rawValue: text) else { return Self.propertiesProblem("invalidLevel", "No such level: \(text)") }
            level = parsed
        } else {
            level = nil
        }
        if let name = query.name, name.count > PropertyKey.maxNameLength {
            return Self.propertiesProblem("invalidName", "A measuring point name has at most \(PropertyKey.maxNameLength) characters")
        }
        func id(_ text: String?, _ name: String) throws -> UUID? {
            guard let text else { return nil }
            guard let id = UUID(uuidString: text) else { throw Abort(.badRequest, reason: "Invalid \(name) id: \(text)") }
            return id
        }
        let homeFilter = try id(query.home, "home")
        let roomFilter = try id(query.room, "room")

        let directory = request.application.functionDirectory
        let storage = request.application.storageReader
        let levels = await directory.levels()
        var currents: [PropertyKey: EntityStorageItem] = [:]
        for item in try await storage.getAllCurrent() { currents[item.key] = item }

        var found: [(key: PropertyKey, place: Components.Schemas.PropertyPlace)] = []
        for entry in await directory.entries() {
            guard let homeId = levels.homeID(named: entry.place.home) else { continue }
            let roomId = entry.place.room.flatMap { levels.roomID(home: entry.place.home, room: $0) }
            found.append((entry.key, .init(homeId: homeId.raw.uuidString,
                                           homeName: entry.place.home.name,
                                           roomId: roomId?.raw.uuidString,
                                           roomName: entry.place.room?.name,
                                           deviceId: entry.deviceID?.raw.uuidString,
                                           deviceName: entry.place.device?.name,
                                           functionName: entry.place.function?.name)))
        }
        // Values of a room or a home hang on no device: they are in the directory as soon as something is stored for them.
        for key in try await storage.getAllKeys() where key.owner.level != .function {
            guard let place = levels.place(of: key.owner), let homeId = levels.homeID(named: place.home) else { continue }
            let roomId = place.room.flatMap { levels.roomID(home: place.home, room: $0) }
            found.append((key, .init(homeId: homeId.raw.uuidString, homeName: place.home.name, roomId: roomId?.raw.uuidString, roomName: place.room?.name)))
        }

        let infos = found
            .filter { candidate in
                (query._type.map { candidate.key.type.rawValue == $0 } ?? true)
                    && (level.map { candidate.key.owner.level == $0 } ?? true)
                    && (query.name.map { candidate.key.name == $0 } ?? true)
                    && (homeFilter.map { candidate.place.homeId == $0.uuidString } ?? true)
                    && (roomFilter.map { candidate.place.roomId == $0.uuidString } ?? true)
            }
            .sorted { lhs, rhs in
                let left = [lhs.place.homeName, lhs.place.roomName ?? "", lhs.place.deviceName ?? "", lhs.place.functionName ?? "", lhs.key.type.rawValue]
                let right = [rhs.place.homeName, rhs.place.roomName ?? "", rhs.place.deviceName ?? "", rhs.place.functionName ?? "", rhs.key.type.rawValue]
                return left.lexicographicallyPrecedes(right)
            }
            .map { candidate -> Components.Schemas.PropertyInfo in
                let current = currents[candidate.key]
                return .init(key: .init(candidate.key),
                             place: candidate.place,
                             valueKind: candidate.key.type.rawValue,
                             unit: ValueDescriptor.descriptor(for: candidate.key.type).unit?.symbol,
                             current: current.map { .init($0) },
                             lastReport: current?.lastReport)
            }
        return .ok(.init(body: .json(infos)))
    }

    private static func propertiesProblem(_ type: String, _ detail: String) -> Operations.GetProperties.Output {
        .badRequest(.init(body: .json(.init(_type: type, title: "Bad request", detail: detail))))
    }

    // MARK: - GET /homes

    func getHomes(_ input: Operations.GetHomes.Input) async throws -> Operations.GetHomes.Output {
        let levels = await request.application.functionDirectory.levels()
        let configured = try await request.application.configReader.load().homes
        let homes = levels.homes.map { home -> Components.Schemas.HomeInfo in
            let config = configured.first { $0.home == home.name }
            return .init(id: home.id.raw.uuidString,
                         name: home.name.name,
                         timeZone: (config?.resolvedTimeZone ?? HeatingRoomSources.defaultTimeZone).identifier,
                         location: config.map { .init(latitude: $0.location.latitude, longitude: $0.location.longitude) })
        }
        return .ok(.init(body: .json(homes.sorted { $0.name < $1.name })))
    }
}

extension Components.Schemas.PropertyKeyRef {
    init(_ key: PropertyKey) {
        self.init(level: key.owner.level.rawValue, id: key.owner.rawID.uuidString, characteristicType: key.type.rawValue, name: key.name)
    }
}

extension PropertyKey {
    /// The key a reference names; `nil` for a malformed level or id or a type this server does not know.
    init?(_ ref: Components.Schemas.PropertyKeyRef) {
        guard let level = PropertyOwner.Level(rawValue: ref.level), let id = UUID(uuidString: ref.id),
              let type = CharacteristicsType(rawValue: ref.characteristicType) else { return nil }
        self.init(owner: PropertyOwner(level: level, id: id), type: type, name: ref.name)
    }
}

extension Components.Schemas.HistoryEntry {
    /// The value goes into the field of its shape; `timestamp` has the fractional seconds the date transcoder writes.
    init(_ change: PropertyChange, origin: Bool) {
        self.init(value: change.value, t: change.timestamp, origin: origin ? change.origin : nil)
    }

    init(_ item: EntityStorageItem) {
        self.init(value: item.value, t: item.timestamp, origin: nil)
    }

    private init(value: Value?, t: Date, origin: String?) {
        var number: Double?
        var flag: Bool?
        var text: String?
        switch value {
        case .number(let double)?: number = double
        case .bool(let bool)?: flag = bool
        case .text(let string)?: text = string
        case nil: break
        }
        self.init(t: t, n: number, b: flag, s: text, o: origin)
    }
}
