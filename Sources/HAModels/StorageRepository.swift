//
//  StorageRepository.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 23.07.24.
//

import Foundation

public protocol StorageRepository: Sendable {
    func getCurrent(_ key: PropertyKey) async throws -> EntityStorageItem?
    /// The last stored state of every entity, in one query; the server loads it once at start.
    func getAllCurrent() async throws -> [EntityStorageItem]

    /// Like ``getAllCurrent()``, for the entities of one characteristic type only.
    func getAllCurrent(of type: CharacteristicsType) async throws -> [EntityStorageItem]

    func add(_ item: EntityStorageItem) async throws

    /// Query entity history with cursor-based pagination
    /// - Parameters:
    ///   - key: The property to query history for
    ///   - startDate: Optional start date for the time range (inclusive)
    ///   - endDate: Optional end date for the time range (exclusive)
    ///   - cursor: Optional cursor timestamp for pagination (fetch items older than this)
    ///   - limit: Maximum number of items to return (default 100)
    /// - Returns: Array of historical entity storage items, ordered by timestamp descending
    func getHistory(
        for key: PropertyKey,
        startDate: Date?,
        endDate: Date?,
        cursor: Date?,
        limit: Int
    ) async throws -> [EntityStorageItem]

    /// The newest `limit` changes of all `keys` together since `startDate` (inclusive, when given), newest first, in one
    /// query: the limit counts across the keys, not per key.
    func getHistory(forAny keys: [PropertyKey], startDate: Date?, limit: Int) async throws -> [EntityStorageItem]

    /// Stores when the entity last reported, a change included. The home manager throttles it to one write per entity
    /// and five minutes; the readers of the current state return the later of it and the newest change's timestamp.
    /// The time only moves forward.
    func recordLastReport(of key: PropertyKey, at date: Date) async throws

    /// Get all unique property keys that have historical data
    /// - Returns: Array of unique keys
    func getAllKeys() async throws -> [PropertyKey]
}

extension StorageRepository {
    public func getAllCurrent(of type: CharacteristicsType) async throws -> [EntityStorageItem] {
        try await getAllCurrent().filter { $0.key.type == type }
    }

    /// Like `getHistory`, but with `includePrevious` the last state before `startDate` is appended as
    /// the oldest item, so a state that began before the window is not lost. Only on the last page.
    public func getHistory(for key: PropertyKey, startDate: Date?, endDate: Date?, cursor: Date?, limit: Int, includePrevious: Bool) async throws -> [EntityStorageItem] {
        var items = try await getHistory(for: key, startDate: startDate, endDate: endDate, cursor: cursor, limit: limit)
        guard includePrevious, let startDate, items.count < limit,
              let previous = try await getHistory(for: key, startDate: nil, endDate: startDate, cursor: nil, limit: 1).first else {
            return items
        }
        items.append(previous)
        return items
    }
}
