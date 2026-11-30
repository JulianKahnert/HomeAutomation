//
//  EntityStorageDbRepository+Functions.swift
//  HomeAutomationServer
//

import Fluent
import Foundation
import HAModels
import SQLKit

/// One stored value of a function, with the time it was taken.
struct FunctionReading: Sendable, Equatable {
    var functionId: UUID
    var timestamp: Date
    var number: Double?
    var text: String?
}

extension EntityStorageDbRepository {
    /// The columns of a reading, joined from a change and its entity; every reading query selects the same four.
    private static var readingColumns: SQLQueryString {
        """
        e.\(ident: "functionId") AS \(ident: "functionId"), c.\(ident: "timestamp") AS \(ident: "timestamp"),
        c.\(ident: "number") AS \(ident: "number"), c.\(ident: "text") AS \(ident: "text")
        """
    }

    /// Newest first, at most `limit + 1` rows of the range (`from` inclusive, `until` exclusive; `exactly` one timestamp).
    private func newestReadings(ofFunction functionId: UUID,
                                characteristicType: CharacteristicsType,
                                from: Date?,
                                until: Date?,
                                exactly: Date? = nil,
                                limit: Int?) async throws -> [FunctionReading] {
        let lower: SQLQueryString = from.map { "AND c.\(ident: "timestamp") >= \(bind: $0)" } ?? ""
        let upper: SQLQueryString = until.map { "AND c.\(ident: "timestamp") < \(bind: $0)" } ?? ""
        let equal: SQLQueryString = exactly.map { "AND c.\(ident: "timestamp") = \(bind: $0)" } ?? ""
        let cap: SQLQueryString = limit.map { "LIMIT \(literal: $0)" } ?? ""
        return try await sqlDatabase().raw("""
            SELECT \(Self.readingColumns)
            FROM \(ident: EntityChangeDbItem.schema) c
            JOIN \(ident: EntityDbItem.schema) e ON e.\(ident: "id") = c.\(ident: "entityId")
            WHERE e.\(ident: "functionId") = \(bind: functionId) AND e.\(ident: "characteristicType") = \(bind: characteristicType.rawValue)
            \(lower) \(upper) \(equal)
            ORDER BY c.\(ident: "timestamp") DESC, c.\(ident: "id") DESC \(cap)
            """)
            .all()
            .map(Self.reading)
    }

    private static func reading(_ row: any SQLRow) throws -> FunctionReading {
        FunctionReading(functionId: try row.decode(column: "functionId", as: UUID.self),
                        timestamp: try row.decode(column: "timestamp", as: Date.self),
                        number: try row.decode(column: "number", as: Double?.self),
                        text: try row.decode(column: "text", as: String?.self))
    }
}

extension EntityStorageDbRepository: FunctionReadStore {
    func currentProperties() async throws -> [FunctionProperty] {
        let entities = try await EntityDbItem.query(on: database()).filter(\.$functionId != nil).all()
        guard !entities.isEmpty else { return [] }
        var current: [PropertyKey: EntityStorageItem] = [:]
        for item in try await getAllCurrent() { current[item.key] = item }
        return entities.compactMap { entity in
            guard let functionId = entity.functionId, let key = entity.key else { return nil }
            guard let item = current[key] else { return nil }
            return FunctionProperty(functionId: functionId,
                                    characteristicType: entity.characteristicType,
                                    value: item.value,
                                    timestamp: item.timestamp,
                                    lastReport: item.lastReport)
        }
    }

    func history(ofFunction functionId: UUID,
                 characteristicType: CharacteristicsType,
                 from: Date?,
                 until: Date?,
                 limit: Int,
                 includePrevious: Bool) async throws -> FunctionHistoryPage {
        var rows = try await newestReadings(ofFunction: functionId, characteristicType: characteristicType, from: from, until: until, limit: limit + 1)
        let hasMore = rows.count > limit
        if hasMore {
            // The cursor is a timestamp ("older than"): a page must not end inside readings of one instant, or the rest of
            // them would never be served.
            let edge = rows[limit - 1].timestamp
            let continuesTheInstant = rows[limit].timestamp == edge
            rows = Array(rows.prefix(limit))
            if continuesTheInstant {
                let ties = try await newestReadings(ofFunction: functionId, characteristicType: characteristicType, from: nil, until: nil, exactly: edge, limit: nil)
                rows = rows.filter { $0.timestamp != edge } + ties
            }
        } else if includePrevious, let from {
            // The reading before the range rides on the last page only.
            let previous = try await newestReadings(ofFunction: functionId, characteristicType: characteristicType, from: nil, until: from, limit: 1)
            rows += previous
        }
        return FunctionHistoryPage(items: rows, hasMore: hasMore)
    }
}
