//
//  ServerClient+History.swift
//  ServerClient
//

import Foundation
import HAModels
import OpenAPIRuntime

/// The answer for one key of `POST /history/query`.
public struct KeyHistory: Sendable, Equatable {
    public let key: PropertyKey
    /// `ok`, `unknownKey`, `invalidKey` or `truncated`; another value from a newer server counts like `ok`.
    public let status: String
    public let valueKind: String?
    /// The unit symbol of the numbers of the kind (`m³`); `nil` for a kind without a unit or from a server that sends none.
    public let unit: String?
    public let lastReport: Date?
    /// The last state before the range; with the last page only.
    public let previous: EntityHistoryItem?
    /// Newest first.
    public let entries: [EntityHistoryItem]
    /// Continues with the older entries; `nil` when none follow.
    public let nextCursor: String?

    public init(key: PropertyKey, status: String, valueKind: String? = nil, unit: String? = nil, lastReport: Date? = nil, previous: EntityHistoryItem? = nil, entries: [EntityHistoryItem] = [], nextCursor: String? = nil) {
        self.key = key
        self.status = status
        self.valueKind = valueKind
        self.unit = unit
        self.lastReport = lastReport
        self.previous = previous
        self.entries = entries
        self.nextCursor = nextCursor
    }
}

extension ServerClient {
    /// The most keys one `POST /history/query` takes.
    public static let maxHistoryKeys = 100

    /// One request of `POST /history/query`: the first page of every key, or the page after the key's cursor.
    /// - Parameters:
    ///   - end: Exclusive; now (server side) when `nil`.
    ///   - sampleSeconds: Only the newest change per time bucket of this length (3600 to 31 days). A server from before the field
    ///     ignores it and returns every change.
    public func queryHistory(keys: [PropertyKey],
                             start: Date,
                             end: Date? = nil,
                             includePrevious: Bool = true,
                             includeOrigin: Bool = false,
                             limitPerKey: Int? = nil,
                             sampleSeconds: Int? = nil,
                             cursors: [PropertyKey: String] = [:]) async throws -> [KeyHistory] {
        let body = Components.Schemas.HistoryQuery(keys: keys.map(Components.Schemas.PropertyKeyRef.init),
                                                   start: start,
                                                   end: end,
                                                   includePrevious: includePrevious,
                                                   includeOrigin: includeOrigin,
                                                   limitPerKey: limitPerKey,
                                                   sampleSeconds: sampleSeconds,
                                                   cursors: cursors.isEmpty ? nil : cursors.map { .init(key: .init($0.key), cursor: $0.value) })
        let response = try await client.queryHistory(body: .json(body))
        switch response {
        case .ok(let answer):
            let results = try answer.body.json.results
            guard results.count == keys.count else { throw InvalidResponseError(reason: "\(results.count) results for \(keys.count) keys") }
            return zip(keys, results).map { key, result in
                KeyHistory(key: key,
                           status: result.status,
                           valueKind: result.valueKind,
                           unit: result.unit,
                           lastReport: result.lastReport,
                           previous: result.previous.map { EntityHistoryItem($0, key: key) },
                           entries: result.entries.map { EntityHistoryItem($0, key: key) },
                           nextCursor: result.nextCursor)
            }
        case .badRequest(let problem):
            throw ServerClientError.badRequest(detail: (try? problem.body.json.detail) ?? (try? problem.body.json.title))
        case .undocumented(let status, _):
            throw ServerClientError(undocumentedStatus: status)
        }
    }

    /// The history of one property, one page: the entries of `start ..< end` newest first and, on the last page and with
    /// `includePrevious`, the state before `start` as the oldest item. The range is 366 days at most (the server answers 400
    /// above it); the cursor is the server's.
    /// One key never meets the server's entry budget (it exceeds the largest `limitPerKey`).
    public func getHistory(key: PropertyKey,
                           start: Date,
                           end: Date? = nil,
                           cursor: String? = nil,
                           limit: Int = 1_000,
                           includePrevious: Bool = true) async throws -> EntityHistoryResponse {
        let result = try await queryHistory(keys: [key],
                                            start: start,
                                            end: end,
                                            includePrevious: includePrevious,
                                            includeOrigin: true,
                                            limitPerKey: limit,
                                            cursors: cursor.map { [key: $0] } ?? [:])[0]
        var items = result.entries
        if let previous = result.previous { items.append(previous) }
        // The time of the last report belongs to the newest change of the property.
        if cursor == nil, let lastReport = result.lastReport, let newest = items.first {
            items[0] = EntityHistoryItem(id: newest.id, timestamp: newest.timestamp, origin: newest.origin, lastReport: lastReport, valueKind: newest.valueKind, value: newest.value)
        }
        return EntityHistoryResponse(items: items, nextCursor: result.nextCursor)
    }

    /// The history of one property of a function; whatever room or name the device had at the time.
    public func getFunctionHistory(functionId: UUID,
                                   valueKind: String,
                                   start: Date,
                                   end: Date? = nil,
                                   cursor: String? = nil,
                                   limit: Int = 1_000,
                                   includePrevious: Bool = true) async throws -> EntityHistoryResponse {
        guard let type = CharacteristicsType(rawValue: valueKind) else { throw InvalidResponseError(reason: "Unknown value kind \(valueKind)") }
        return try await getHistory(key: PropertyKey(function: FunctionID(functionId), type: type), start: start, end: end, cursor: cursor, limit: limit, includePrevious: includePrevious)
    }
}

extension EntityHistoryItem {
    init(_ entry: Components.Schemas.HistoryEntry, key: PropertyKey) {
        let value: Value? = entry.n.map { .number($0) } ?? entry.b.map { .bool($0) } ?? entry.s.map { .text($0) }
        self.init(timestamp: entry.t, origin: entry.o, valueKind: value == nil ? nil : key.type.rawValue, value: value)
    }
}

extension Components.Schemas.PropertyKeyRef {
    init(_ key: PropertyKey) {
        self.init(level: key.owner.level.rawValue, id: key.owner.rawID.uuidString, characteristicType: key.type.rawValue, name: key.name)
    }
}

extension PropertyKey {
    /// `nil` for a level, an id or a characteristic type this client does not know.
    init?(_ ref: Components.Schemas.PropertyKeyRef) {
        guard let level = PropertyOwner.Level(rawValue: ref.level), let id = UUID(uuidString: ref.id),
              let type = CharacteristicsType(rawValue: ref.characteristicType) else { return nil }
        self.init(owner: PropertyOwner(level: level, id: id), type: type, name: ref.name)
    }
}
