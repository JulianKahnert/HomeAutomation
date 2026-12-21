//
//  ReadSideFixtures.swift
//  HomeAutomationServer
//

import Foundation
import HAApplicationLayer
@testable import HAImplementations
import HAModels
@testable import ServerKit
import Shared
import XCTVapor

/// A storage that keeps what it is given and answers like the database does: the newest change is the current state,
/// the history is newest first. Lets the read routes run without MySQL and without a core.
actor MemoryStorage: StorageRepository, HistoryQueryStore {
    private var changes: [PropertyKey: [EntityStorageItem]] = [:]
    private var lastReports: [PropertyKey: Date] = [:]
    private var added = 0
    /// The properties in the order their changes were stored.
    private(set) var addedKeys: [PropertyKey] = []
    private var waiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    init(seed: [EntityStorageItem] = []) {
        for item in seed.sorted(by: { $0.timestamp < $1.timestamp }) {
            changes[item.key, default: []].append(item)
            if let lastReport = item.lastReport { lastReports[item.key] = lastReport }
        }
    }

    func getCurrent(_ key: PropertyKey) async throws -> EntityStorageItem? {
        guard var item = changes[key]?.last else { return nil }
        item.lastReport = lastReports[key] ?? item.lastReport
        return item
    }

    func getAllCurrent() async throws -> [EntityStorageItem] {
        var items: [EntityStorageItem] = []
        for key in changes.keys {
            if let item = try await getCurrent(key) { items.append(item) }
        }
        return items
    }

    func add(_ item: EntityStorageItem) async throws {
        var stored = item
        stored.lastReport = nil
        changes[item.key, default: []].append(stored)
        if let lastReport = item.lastReport { lastReports[item.key] = lastReport }
        added += 1
        addedKeys.append(item.key)
        let ready = waiters.filter { $0.count <= added }
        waiters.removeAll { $0.count <= added }
        for waiter in ready { waiter.continuation.resume() }
    }

    func recordLastReport(of key: PropertyKey, at date: Date) async throws {
        lastReports[key] = date
    }

    func getHistory(for key: PropertyKey, startDate: Date?, endDate: Date?, cursor: Date?, limit: Int) async throws -> [EntityStorageItem] {
        let items = (changes[key] ?? []).filter { item in
            (startDate.map { item.timestamp >= $0 } ?? true) && (endDate.map { item.timestamp < $0 } ?? true) && (cursor.map { item.timestamp < $0 } ?? true)
        }
        return Array(items.sorted { $0.timestamp > $1.timestamp }.prefix(limit))
    }

    func getHistory(forAny keys: [PropertyKey], startDate: Date?, limit: Int) async throws -> [EntityStorageItem] {
        let items = keys.flatMap { changes[$0] ?? [] }.filter { item in startDate.map { item.timestamp >= $0 } ?? true }
        return Array(items.sorted { $0.timestamp > $1.timestamp }.prefix(limit))
    }

    func getAllKeys() async throws -> [PropertyKey] { Array(changes.keys) }

    /// The ids of the changes are the order they were stored in.
    func historyPage(of key: PropertyKey, start: Date, end: Date, after cursor: HistoryCursor?, limit: Int, sampleSeconds: Int?, includePrevious: Bool) async throws -> StoredHistoryPage? {
        guard let stored = changes[key] else { return nil }
        let all = stored.enumerated().map { PropertyChange(id: $0.offset + 1, timestamp: $0.element.timestamp, value: $0.element.value, origin: $0.element.origin.rawValue) }
            .sorted { ($0.timestamp, $0.id) > ($1.timestamp, $1.id) }
        let inRange = all.filter { $0.timestamp >= start && $0.timestamp < end }.page(after: cursor, sampleSeconds: sampleSeconds)
        let newest = all.first?.timestamp
        return StoredHistoryPage(changes: Array(inRange.prefix(limit)),
                                 hasMore: inRange.count > limit,
                                 previous: includePrevious && inRange.count <= limit ? all.first { $0.timestamp < start } : nil,
                                 lastReport: cursor == nil ? (lastReports[key] ?? newest).map { max($0, newest ?? $0) } : nil)
    }

    /// Returns once `count` changes were added, without polling; fails the test after `timeout` instead of hanging.
    func waitForChanges(_ count: Int, timeout: Duration = .seconds(10), file: StaticString = #filePath, line: UInt = #line) async {
        guard added < count else { return }
        do {
            try await raceTimeout(timeout, timeoutError: { TestWaitTimeout() }, operation: { await self.registerWaiter(count) })
        } catch {
            XCTFail("Fewer than \(count) changes were added within \(timeout)", file: file, line: line)
        }
    }

    private func registerWaiter(_ count: Int) async {
        guard added < count else { return }
        await withCheckedContinuation { waiters.append((count, $0)) }
    }
}

extension [PropertyChange] {
    /// What the database returns after `cursor` from these changes, newest first: all of them, or the newest per time bucket.
    func page(after cursor: HistoryCursor?, sampleSeconds: Int?) -> [PropertyChange] {
        guard let sampleSeconds else { return filter { cursor?.precedes($0) ?? true } }
        var seen: Set<Int64> = []
        return filter { change in
            guard cursor.map({ HistorySampling.continues(change.timestamp, after: $0, seconds: sampleSeconds) }) ?? true else { return false }
            return seen.insert(HistorySampling.bucketStart(of: Microseconds.count(of: change.timestamp), seconds: sampleSeconds)).inserted
        }
    }
}

/// A configuration that is stored already.
struct StoredConfig: ConfigReading {
    let config: ConfigDTO

    func load() async throws -> ConfigDTO { config }
}

extension Application {
    /// Wires the event loop to a stream of its own and runs it; the returned task ends it. The `HomeManager` and
    /// `AutomationService` must be set before.
    func startEventLoop() -> Task<Void, Never> {
        let (stream, continuation) = AsyncStream.makeStream(of: HomeInput.self)
        homeEventsStream = stream
        homeEventsContinuation = continuation
        let job = HomeEventProcessingJob(gauge: eventLoopGauge,
                                         homeEventsStream: stream,
                                         automationService: automationService,
                                         homeManager: homeManager)
        return Task { await job.run() }
    }
}

/// A wait in a test that did not end in time.
struct TestWaitTimeout: Error {}
