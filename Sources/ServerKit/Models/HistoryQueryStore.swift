//
//  HistoryQueryStore.swift
//  HomeAutomationServer
//

import Fluent
import Foundation
import HAModels

/// One stored change of a property with the row id that orders changes of equal timestamps.
struct PropertyChange: Sendable, Equatable {
    var id: Int
    var timestamp: Date
    /// `nil` when the column of the value kind's shape is empty (a value a future type cannot hold).
    var value: Value?
    var origin: String
}

/// Microsecond timestamps, the precision of the stored `DATETIME(6)` columns.
enum Microseconds {
    static func count(of date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1_000_000).rounded())
    }

    /// The date to bind for an exact microsecond count. mysql-nio writes `Date` by truncating the fractional part to whole
    /// microseconds, and a double at this magnitude is a fraction of a microsecond off, so the exact value could truncate to
    /// the microsecond below. Half a microsecond on top keeps the truncation on the intended one, whatever the rounding error.
    static func bound(_ micros: Int64) -> Date {
        let seconds = micros.quotientAndRemainder(dividingBy: 1_000_000)
        return Date(timeIntervalSince1970: Double(seconds.quotient) + (Double(seconds.remainder) + 0.5) / 1_000_000)
    }
}

/// Where a history page continues: strictly older than this change in the stored order (timestamp, then row id), so changes
/// with equal timestamps are never skipped and never repeated. Written as an opaque string. The timestamp is kept as integer
/// microseconds, so the comparison in the database is exact.
struct HistoryCursor: Sendable, Equatable {
    var micros: Int64
    var id: Int

    init(timestamp: Date, id: Int) {
        self.micros = Microseconds.count(of: timestamp)
        self.id = id
    }

    init(_ change: PropertyChange) {
        self.init(timestamp: change.timestamp, id: change.id)
    }

    /// `nil` for a string this server did not write.
    init?(_ text: String) {
        guard let data = Data(base64Encoded: text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + String(repeating: "=", count: (4 - text.count % 4) % 4)),
              let plain = String(data: data, encoding: .utf8) else { return nil }
        let parts = plain.split(separator: ".")
        guard parts.count == 3, parts[0] == "h1", let micros = Int64(parts[1]), let id = Int(parts[2]) else { return nil }
        self.micros = micros
        self.id = id
    }

    /// The cursor of a key the request budget kept from starting: it continues at the beginning of the range, as no cursor does.
    static let notStartedText = "start"

    var timestamp: Date { Date(timeIntervalSince1970: Double(micros) / 1_000_000) }

    /// The date to bind in a filter on the timestamp column, see ``Microseconds/bound(_:)``.
    var boundTimestamp: Date { Microseconds.bound(micros) }

    var text: String {
        let plain = "h1.\(micros).\(id)"
        return Data(plain.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// Whether a change lies strictly after this cursor in the newest-first order of the history.
    func precedes(_ change: PropertyChange) -> Bool {
        let stamp = Microseconds.count(of: change.timestamp)
        return stamp < micros || (stamp == micros && change.id < id)
    }
}

/// The time buckets a sampled history is thinned out to. Aligned to the Unix epoch, so every page and every range cuts
/// time at the same instants.
enum HistorySampling {
    /// The start of the bucket `micros` lies in, in microseconds.
    static func bucketStart(of micros: Int64, seconds: Int) -> Int64 {
        let length = Int64(seconds) * 1_000_000
        let remainder = micros % length
        return micros - (remainder < 0 ? remainder + length : remainder)
    }

    /// Whether a change continues a sampled page: its bucket lies before the one the cursor's change stood for.
    static func continues(_ timestamp: Date, after cursor: HistoryCursor, seconds: Int) -> Bool {
        Microseconds.count(of: timestamp) < bucketStart(of: cursor.micros, seconds: seconds)
    }
}

/// One page of the history of a property.
struct StoredHistoryPage: Sendable, Equatable {
    /// Newest first, at most the asked limit.
    var changes: [PropertyChange]
    /// Whether older changes of the range follow.
    var hasMore: Bool
    /// The last change before the range; only asked for, and only set, on the last page.
    var previous: PropertyChange?
    /// When the property last reported, an unchanged report included; only on a page without a cursor.
    var lastReport: Date?
}

/// What `POST /history/query` reads: the stored changes of a property, one page at a time.
protocol HistoryQueryStore: Sendable {
    /// `nil` for a property the store has no directory row for.
    /// - Parameters:
    ///   - start: Inclusive.
    ///   - end: Exclusive.
    ///   - cursor: Continues with the changes older than it; with `sampleSeconds`, with the buckets before its own.
    ///   - sampleSeconds: Only the newest change of each ``HistorySampling`` bucket of this length; every change when `nil`.
    func historyPage(of key: PropertyKey, start: Date, end: Date, after cursor: HistoryCursor?, limit: Int, sampleSeconds: Int?, includePrevious: Bool) async throws -> StoredHistoryPage?

    /// The pages of several properties at once, in the order of `requests`; `nil` for a property without a directory row.
    func historyPages(for requests: [HistoryPageRequest], start: Date, end: Date, limit: Int, sampleSeconds: Int?, includePrevious: Bool) async throws -> [StoredHistoryPage?]
}

/// One property of a batch read and where its page continues.
struct HistoryPageRequest: Sendable, Equatable {
    var key: PropertyKey
    var cursor: HistoryCursor?
}

extension HistoryQueryStore {
    /// One after the other; a store with a cheaper way overrides it.
    func historyPages(for requests: [HistoryPageRequest], start: Date, end: Date, limit: Int, sampleSeconds: Int?, includePrevious: Bool) async throws -> [StoredHistoryPage?] {
        var pages: [StoredHistoryPage?] = []
        for request in requests {
            pages.append(try await historyPage(of: request.key, start: start, end: end, after: request.cursor, limit: limit, sampleSeconds: sampleSeconds, includePrevious: includePrevious))
        }
        return pages
    }
}

extension EntityStorageDbRepository: HistoryQueryStore {
    /// Most keys read at the same time: the database pool is shared with the event loop.
    private static let maxConcurrentHistoryReads = 8

    func historyPage(of key: PropertyKey, start: Date, end: Date, after cursor: HistoryCursor?, limit: Int, sampleSeconds: Int?, includePrevious: Bool) async throws -> StoredHistoryPage? {
        guard let entity = try await findEntity(key) else { return nil }
        return try await historyPage(of: key, entity: entity, start: start, end: end, after: cursor, limit: limit, sampleSeconds: sampleSeconds, includePrevious: includePrevious)
    }

    func historyPages(for requests: [HistoryPageRequest], start: Date, end: Date, limit: Int, sampleSeconds: Int?, includePrevious: Bool) async throws -> [StoredHistoryPage?] {
        let entities = try await findEntities(requests.map(\.key))
        var pages = [StoredHistoryPage?](repeating: nil, count: requests.count)
        let known = requests.indices.filter { entities[requests[$0].key] != nil }
        try await withThrowingTaskGroup(of: (Int, StoredHistoryPage).self) { group in
            var remaining = known.makeIterator()
            func startNext() {
                guard let index = remaining.next(), let entity = entities[requests[index].key] else { return }
                let request = requests[index]
                group.addTask {
                    (index, try await self.historyPage(of: request.key, entity: entity, start: start, end: end, after: request.cursor, limit: limit, sampleSeconds: sampleSeconds, includePrevious: includePrevious))
                }
            }
            for _ in 0..<Self.maxConcurrentHistoryReads { startNext() }
            while let (index, page) = try await group.next() {
                pages[index] = page
                startNext()
            }
        }
        return pages
    }

    /// The entities of all keys in one query; the `IN` lists over-select (types times owners), the match is exact.
    private func findEntities(_ keys: [PropertyKey]) async throws -> [PropertyKey: EntityDbItem] {
        guard !keys.isEmpty else { return [:] }
        let wanted = Set(keys)
        var functions: [UUID] = []
        var rooms: [UUID] = []
        var homes: [UUID] = []
        for key in wanted {
            switch key.owner {
            case .function(let id): functions.append(id.raw)
            case .room(let id): rooms.append(id.raw)
            case .home(let id): homes.append(id.raw)
            }
        }
        let rows = try await EntityDbItem.query(on: database())
            .filter(\.$characteristicType ~~ Set(wanted.map(\.type.rawValue)))
            .group(.or) { owners in
                if !functions.isEmpty { owners.filter(\.$functionId ~~ functions) }
                if !rooms.isEmpty { owners.filter(\.$roomId ~~ rooms) }
                if !homes.isEmpty { owners.filter(\.$homeId ~~ homes) }
            }
            .all()
        var found: [PropertyKey: EntityDbItem] = [:]
        for row in rows {
            if let key = row.key, wanted.contains(key) { found[key] = row }
        }
        return found
    }

    private func historyPage(of key: PropertyKey, entity: EntityDbItem, start: Date, end: Date, after cursor: HistoryCursor?, limit: Int, sampleSeconds: Int?, includePrevious: Bool) async throws -> StoredHistoryPage {
        let entityKey = try entity.requireID()
        let shape = ValueDescriptor.descriptor(for: key.type).shape
        func change(_ row: EntityChangeDbItem) throws -> PropertyChange {
            PropertyChange(id: try row.requireID(), timestamp: row.timestamp, value: row.value(shape: shape), origin: row.origin)
        }

        var rows: [PropertyChange]
        if let sampleSeconds {
            rows = try await sampledChanges(of: entityKey, start: start, end: end, after: cursor, limit: limit + 1, sampleSeconds: sampleSeconds).map(change)
        } else {
            rows = try await changes(of: entityKey, start: start, end: end, after: cursor, limit: limit + 1).map(change)
        }
        let hasMore = rows.count > limit
        if hasMore { rows = Array(rows.prefix(limit)) }

        var previous: PropertyChange?
        if includePrevious, !hasMore {
            previous = try await EntityChangeDbItem.query(on: database())
                .filter(\.$entity.$id == entityKey)
                .filter(\.$timestamp < start)
                .sort(\.$timestamp, .descending).sort(\.$id, .descending)
                .first().map(change)
        }

        var lastReport: Date?
        if cursor == nil {
            let newest = try await EntityChangeDbItem.query(on: database())
                .filter(\.$entity.$id == entityKey)
                .sort(\.$timestamp, .descending).sort(\.$id, .descending)
                .first()
            // The stored time of the last report is throttled, so a newer change counts through its own timestamp.
            lastReport = newest.map { max(entity.lastReport ?? $0.timestamp, $0.timestamp) } ?? entity.lastReport
        }
        return StoredHistoryPage(changes: rows, hasMore: hasMore, previous: previous, lastReport: lastReport)
    }

    /// Every change of `start ..< end` older than the cursor, newest first.
    private func changes(of entityKey: UUID, start: Date, end: Date, after cursor: HistoryCursor?, limit: Int) async throws -> [EntityChangeDbItem] {
        var query = EntityChangeDbItem.query(on: database())
            .filter(\.$entity.$id == entityKey)
            .filter(\.$timestamp >= start)
            .filter(\.$timestamp < end)
        if let cursor {
            // Older in the stored order: an earlier timestamp, or the same instant with a smaller row id. The bound date is
            // exact to the microsecond after mysql-nio's truncation, so the tie test sees the stored value.
            let bound = cursor.boundTimestamp
            query = query.group(.or) { older in
                older.filter(\.$timestamp < bound)
                older.group(.and) { tied in
                    tied.filter(\.$timestamp == bound)
                    tied.filter(\.$id < cursor.id)
                }
            }
        }
        return try await query.sort(\.$timestamp, .descending).sort(\.$id, .descending).limit(limit).all()
    }

    /// The newest change of each bucket of `start ..< end`, newest first; after a cursor, of the buckets before the cursor's.
    private func sampledChanges(of entityKey: UUID, start: Date, end: Date, after cursor: HistoryCursor?, limit: Int, sampleSeconds: Int) async throws -> [EntityChangeDbItem] {
        let bucketStart = cursor.map { Microseconds.bound(HistorySampling.bucketStart(of: $0.micros, seconds: sampleSeconds)) }
        let olderThan = min(end, bucketStart ?? end)
        // The inner query needs `idx_entityChanges_entity_timestamp` only, so the table is read once per bucket, not per change;
        // the outer one picks the last written of tied changes.
        return try await sqlDatabase().raw("""
            SELECT newest.*
            FROM (SELECT MAX(c.\(ident: "timestamp")) AS \(ident: "bucketNewest")
                  FROM \(ident: EntityChangeDbItem.schema) c
                  WHERE c.\(ident: "entityId") = \(bind: entityKey)
                    AND c.\(ident: "timestamp") >= \(bind: start) AND c.\(ident: "timestamp") < \(bind: olderThan)
                  GROUP BY TIMESTAMPDIFF(SECOND, '1970-01-01', c.\(ident: "timestamp")) DIV \(bind: sampleSeconds)
                  ORDER BY \(ident: "bucketNewest") DESC
                  LIMIT \(bind: limit)) AS sampled,
            LATERAL (SELECT r.* FROM \(ident: EntityChangeDbItem.schema) r
                     WHERE r.\(ident: "entityId") = \(bind: entityKey) AND r.\(ident: "timestamp") = sampled.\(ident: "bucketNewest")
                     ORDER BY r.\(ident: "id") DESC
                     LIMIT 1) AS newest
            ORDER BY newest.\(ident: "timestamp") DESC
            """)
            .all(decodingFluent: EntityChangeDbItem.self)
    }
}
