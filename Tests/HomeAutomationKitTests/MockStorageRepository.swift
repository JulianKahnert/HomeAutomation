//
//  MockStorageRepository.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 29.07.24.
//

import Foundation
import HAModels

final class MockStorageRepository: StorageRepository, @unchecked Sendable {
    private let lock = NSLock()
    private var storedItems: [EntityStorageItem]

    /// The persist task of a HomeManager appends while a test or a read looks, so every access takes the lock.
    var items: [EntityStorageItem] {
        get { lock.withLock { storedItems } }
        set { lock.withLock { storedItems = newValue } }
    }

    init(items: [EntityStorageItem] = []) {
        self.storedItems = items
    }

    func getCurrent(_ key: PropertyKey) async throws -> EntityStorageItem? {
        return items.last { $0.key == key }
    }

    func getAllCurrent() async throws -> [EntityStorageItem] {
        Array(Dictionary(items.map { ($0.key, $0) }, uniquingKeysWith: { _, newer in newer }).values)
    }

    func add(_ item: EntityStorageItem) async throws {
        lock.withLock { storedItems.append(item) }
    }

    func getHistory(
        for key: PropertyKey,
        startDate: Date?,
        endDate: Date?,
        cursor: Date?,
        limit: Int
    ) async throws -> [EntityStorageItem] {
        lock.withLock { singleCalls += 1 }
        var filtered = items.filter { $0.key == key }

        if let startDate {
            filtered = filtered.filter { $0.timestamp >= startDate }
        }

        if let endDate {
            filtered = filtered.filter { $0.timestamp < endDate }
        }

        if let cursor {
            filtered = filtered.filter { $0.timestamp < cursor }
        }

        return Array(filtered.sorted { $0.timestamp > $1.timestamp }.prefix(limit))
    }

    /// How often the history of several properties was asked for at once, and how often of one.
    var batchHistoryCalls: Int { lock.withLock { batchCalls } }
    var singleHistoryCalls: Int { lock.withLock { singleCalls } }
    private var batchCalls = 0
    private var singleCalls = 0

    func getHistory(forAny keys: [PropertyKey], startDate: Date?, limit: Int) async throws -> [EntityStorageItem] {
        lock.withLock { batchCalls += 1 }
        let wanted = Set(keys)
        var filtered = items.filter { wanted.contains($0.key) }
        if let startDate { filtered = filtered.filter { $0.timestamp >= startDate } }
        return Array(filtered.sorted { $0.timestamp > $1.timestamp }.prefix(limit))
    }

    /// The times of the last report that were handed to the storage, in order.
    var lastReportWrites: [(key: PropertyKey, date: Date)] {
        lock.withLock { writtenLastReports }
    }
    private var writtenLastReports: [(key: PropertyKey, date: Date)] = []

    func recordLastReport(of key: PropertyKey, at date: Date) async throws {
        lock.withLock { writtenLastReports.append((key, date)) }
    }

    func getAllKeys() async throws -> [PropertyKey] {
        var seen = Set<PropertyKey>()
        var uniqueEntityIds: [PropertyKey] = []

        for item in items where !seen.contains(item.key) {
            seen.insert(item.key)
            uniqueEntityIds.append(item.key)
        }

        return uniqueEntityIds
    }
}
