//
//  BatchQueryTests.swift
//  HomeAutomationKitTests
//

import Foundation
@testable import HAApplicationLayer
@testable import HAModels
import Testing

/// The query helpers of a `FunctionQuery` ask once for all properties that fit, not once per property.
struct BatchQueryTests {
    private let left = testKey(placeId: "room", name: "left", characteristicsName: nil, characteristic: .temperatureSensor)
    private let right = testKey(placeId: "room", name: "right", characteristicsName: nil, characteristic: .temperatureSensor)
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func reading(_ key: PropertyKey, minutes: Double, celsius: Double) -> EntityStorageItem {
        EntityStorageItem(key: key, timestamp: start.addingTimeInterval(minutes * 60), temperatureInC: Measurement(value: celsius, unit: .celsius))
    }

    private func makeManager(_ storage: MockStorageRepository) async -> HomeManager {
        await HomeManager(getAdapter: { nil },
                          storageRepo: storage,
                          notificationSender: MockNotificationSender(),
                          location: Location(latitude: 0, longitude: 0),
                          retryTicks: AsyncStream { _ in })
    }

    @Test("The full history of several properties is one storage read and the limit counts across all of them")
    func fullHistoryOfSeveralKeysIsOneRead() async {
        let storage = MockStorageRepository(items: [
            reading(left, minutes: 1, celsius: 1), reading(right, minutes: 2, celsius: 2),
            reading(left, minutes: 3, celsius: 3), reading(right, minutes: 4, celsius: 4)
        ])
        let manager = await makeManager(storage)

        let history = await manager.getFullEntityHistory(with: [left, right], limit: 3)

        #expect(history.compactMap { $0.temperatureInC?.value } == [4, 3, 2])
        #expect(storage.batchHistoryCalls == 1)
        #expect(storage.singleHistoryCalls == 0)
    }

    @Test("A change held in memory and in the database is listed once")
    func memoryAndDatabaseOverlapOnce() async {
        let stored = reading(left, minutes: 1, celsius: 1)
        let manager = await makeManager(MockStorageRepository(items: [stored]))
        await manager.addEntityHistory(stored)

        let history = await manager.getFullEntityHistory(with: [left, right], limit: 10)

        #expect(history.count == 1)
    }

    @Test("The current states of several properties come in one call; an unknown one is left out")
    func currentStatesOfSeveralKeys() async {
        let manager = await makeManager(MockStorageRepository())
        await manager.addEntityHistory(reading(left, minutes: 1, celsius: 1))

        let items = await manager.getCurrentEntities(with: [left, right])

        #expect(items.map(\.key) == [left])
    }

    @Test("The newest report of several properties is the latest of them")
    func lastReportOfSeveralKeys() async {
        let clock = TestClock(start)
        let manager = await HomeManager(getAdapter: { nil },
                                        storageRepo: MockStorageRepository(),
                                        notificationSender: MockNotificationSender(),
                                        location: Location(latitude: 0, longitude: 0),
                                        retryTicks: AsyncStream { _ in },
                                        now: { clock.date })
        clock.date = start.addingTimeInterval(60)
        await manager.addEntityHistory(reading(left, minutes: 1, celsius: 1))
        clock.date = start.addingTimeInterval(300)
        await manager.addEntityHistory(reading(right, minutes: 5, celsius: 1))

        #expect(await manager.lastReport(ofAny: [left, right]) == start.addingTimeInterval(300))
        #expect(await manager.lastReport(ofAny: []) == nil)
    }

    @Test("The recent history of several properties is one list, newest first")
    func recentHistoryOfSeveralKeys() async {
        let manager = await makeManager(MockStorageRepository())
        await manager.addEntityHistory(reading(left, minutes: 1, celsius: 1))
        await manager.addEntityHistory(reading(right, minutes: 2, celsius: 2))
        await manager.addEntityHistory(reading(left, minutes: 3, celsius: 3))

        let history = await manager.getEntityHistory(with: [left, right], since: start.addingTimeInterval(90))

        #expect(history.compactMap { $0.temperatureInC?.value } == [3, 2])
    }
}
