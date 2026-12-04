//
//  HeatingReading.swift
//  HAModels
//

import Foundation

/// What the stored history of one property says over a range: the state before the range, the changes inside it and the
/// time the property last reported.
public struct HeatingHistorySeries: Sendable, Equatable {
    /// The last state before the range; `nil` when the property has none.
    public var previous: EntityStorageItem?
    /// The changes in `start ..< end`, oldest first.
    public var entries: [EntityStorageItem]
    /// When the property last reported, an unchanged report included; `nil` until it has reported once.
    public var lastReport: Date?

    public init(previous: EntityStorageItem? = nil, entries: [EntityStorageItem] = [], lastReport: Date? = nil) {
        self.previous = previous
        self.entries = entries
        self.lastReport = lastReport
    }

    /// The previous state and the changes of the range, oldest first.
    public var all: [EntityStorageItem] { (previous.map { [$0] } ?? []) + entries }
}

/// The batch read the heating builders need: the history of all the keys of one screen at once, so a source can answer
/// with one request. The server's database and the app's `POST /history/query` client both implement it.
public protocol HeatingHistoryReading: Sendable {
    /// The history of every key in `start ..< end`. A key the reader does not know answers an empty series.
    func history(of keys: [PropertyKey], start: Date, end: Date) async throws -> [PropertyKey: HeatingHistorySeries]

    /// The same, and the items carry their origin only when `includeOrigin` is set: the events read it (who closed a window), the
    /// samples do not. A reader that always has the origin at hand needs not override it.
    func history(of keys: [PropertyKey], start: Date, end: Date, includeOrigin: Bool) async throws -> [PropertyKey: HeatingHistorySeries]
}

public extension HeatingHistoryReading {
    func history(of keys: [PropertyKey], start: Date, end: Date, includeOrigin: Bool) async throws -> [PropertyKey: HeatingHistorySeries] {
        try await history(of: keys, start: start, end: end)
    }
}

/// The executed radiator commands the events are built from.
public protocol HeatingCommandReading: Sendable {
    /// The executed heating writes to `functions` that matter for `start ..< end`, oldest first. The reader reaches back
    /// ``HeatingCommandLookback/interval`` before `start`: an open window or a burning fireplace that began earlier
    /// still shows, but the whole write history is never loaded.
    func heatingWrites(functions: Set<FunctionID>, start: Date, end: Date) async throws -> [ActionLogItem]
}

public enum HeatingCommandLookback {
    /// How far before the range a reader reaches for writes.
    public static let interval: TimeInterval = 24 * 3_600
}

/// ``HeatingHistoryReading`` over a ``StorageRepository``: one paged read per key.
public struct StorageHistoryReader: HeatingHistoryReading {
    private let storage: any StorageRepository
    private let lastReport: @Sendable (PropertyKey) async -> Date?

    /// - Parameter lastReport: When an entity last reported; the storage's current state by default.
    public init(storage: any StorageRepository, lastReport: (@Sendable (PropertyKey) async -> Date?)? = nil) {
        self.storage = storage
        let storage = storage
        self.lastReport = lastReport ?? { key in (try? await storage.getCurrent(key))?.lastReport }
    }

    public func history(of keys: [PropertyKey], start: Date, end: Date) async throws -> [PropertyKey: HeatingHistorySeries] {
        var result: [PropertyKey: HeatingHistorySeries] = [:]
        for key in Set(keys) {
            result[key] = HeatingHistorySeries(previous: try await storage.getHistory(for: key, startDate: nil, endDate: start, cursor: nil, limit: 1).first,
                                               entries: try await entries(of: key, start: start, end: end),
                                               lastReport: await lastReport(key))
        }
        return result
    }

    /// Pages by cursor, because seven days of a temperature exceed one page.
    private func entries(of key: PropertyKey, start: Date, end: Date) async throws -> [EntityStorageItem] {
        let pageSize = 1_000
        var items: [EntityStorageItem] = []
        var cursor: Date?
        while true {
            let page = try await storage.getHistory(for: key, startDate: start, endDate: end, cursor: cursor, limit: pageSize)
            items += page
            guard page.count == pageSize, let oldest = page.last else { break }
            cursor = oldest.timestamp
        }
        return items.sorted { $0.timestamp < $1.timestamp }
    }
}

/// ``HeatingCommandReading`` over a ``JournalStore``.
public struct JournalCommandReader: HeatingCommandReading {
    private let journal: any JournalStore

    public init(journal: any JournalStore) {
        self.journal = journal
    }

    public func heatingWrites(functions: Set<FunctionID>, start: Date, end: Date) async throws -> [ActionLogItem] {
        try await journal.heatingWrites(functions: functions, startDate: start.addingTimeInterval(-HeatingCommandLookback.interval), endDate: end)
    }
}
