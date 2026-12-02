//
//  ShouldTriggerMemoryTests.swift
//  HomeAutomationKitTests
//

import Foundation
@testable import HAApplicationLayer
@testable import HAImplementations
import HAModels
import Testing

/// Whether the code running is a decision; the background save of a change reads the database on its own task.
private enum Decision {
    @TaskLocal static var isRunning = false
}

/// Every repository answers while the server starts and counts the reads a decision makes after it; it must make none.
private actor Repositories: StorageRepository {
    private(set) var callsAfterStart = 0
    private var blocked = false
    func block() { blocked = true }
    private func touch() { if blocked, Decision.isRunning { callsAfterStart += 1 } }

    func getCurrent(_ key: PropertyKey) async throws -> EntityStorageItem? { touch(); return nil }
    func getAllCurrent() async throws -> [EntityStorageItem] { touch(); return [] }
    func add(_ item: EntityStorageItem) async throws {} // the background save of a change is no read
    func getHistory(for key: PropertyKey, startDate: Date?, endDate: Date?, cursor: Date?, limit: Int) async throws -> [EntityStorageItem] { touch(); return [] }

    func getHistory(forAny keys: [PropertyKey], startDate: Date?, limit: Int) async throws -> [EntityStorageItem] { touch(); return [] }
    func getAllKeys() async throws -> [PropertyKey] { touch(); return [] }
    func recordLastReport(of key: PropertyKey, at date: Date) async throws {}
}

@Suite("shouldTrigger reads memory only")
@HomeManagerActor
struct ShouldTriggerMemoryTests {
    private let radiator = Radiator(query: .init(room: "Kitchen", device: "Left"))
    private let window = WindowContactSensor(query: .init(room: "Kitchen", device: "Window"))
    private let motion = EveMotion(query: .init(room: "Kueche", device: "Motion"))
    private let light = LightBulbDimmable(query: .init(room: "Kueche", device: "Light"))
    private let roomSensor = FunctionQuery(home: testHome, room: "Keller", kind: .temperatureSensor, device: "Raumsensor")
    private let now = Date()

    private func makeHomeManager(_ repositories: Repositories, journal: Journal = Journal(store: InMemoryJournalStore())) async -> HomeManager {
        await HomeManager(getAdapter: { nil },
                          storageRepo: repositories,
                          notificationSender: MockNotificationSender(),
                          location: Location(latitude: 0, longitude: 0),
                          directory: testDirectory(radiator, window, motion, light, roomSensor),
                          journal: journal,
                          retryTicks: AsyncStream { _ in })
    }

    private func automations() -> [any Automatable] {
        [RoomHeating("heating",
                     home: testHome,
                     room: "Kitchen",
                     radiators: [radiator],
                     contacts: [.window(window), .fireplace(testFireplaceRoom)],
                     configuration: HeatingConfiguration(standardPlan: HeatingPlan([]))),
         FireplaceReminder(room: testFireplaceRoom, roomSensor: roomSensor),
         MotionAtNight("motion", motionSensors: [motion], lightSensor: motion, lights: [light], minBrightness: 0.1),
         DatabaseCleanup()]
    }

    @Test("No automation reaches a repository while deciding")
    func noRepositoryCall() async throws {
        let repositories = Repositories()
        let homeManager = await makeHomeManager(repositories)
        await homeManager.loadCurrentStates(timeout: .seconds(2))
        await repositories.block()

        let reading = EntityStorageItem(key: roomSensor.testKey, timestamp: now, temperatureInC: Measurement(value: 20, unit: .celsius))
        let closed = EntityStorageItem(key: window.contactSensorQuery.testKey, isContactOpen: false)
        let moving = EntityStorageItem(key: motion.motionSensorQuery.testKey, motionDetected: true)
        let events: [HomeEvent] = [.change(entity: reading), .change(entity: closed), .change(entity: moving), .serverStarted,
                                   .time(date: now), .change(entity: EntityStorageItem(key: testFireplaceRoom.stateQuery.testKey, isFireplaceOn: true)), .sunset(testHome)]
        for event in events { await homeManager.addEntityHistory(event.item) }
        for automation in automations() {
            for event in events {
                _ = try? await Decision.$isRunning.withValue(true) { try await automation.shouldTrigger(with: event, using: homeManager) }
            }
        }

        #expect(await repositories.callsAfterStart == 0)
    }

    @Test("With the storage blocked a motion event still triggers at once")
    func motionTriggersWithoutStorage() async throws {
        let repositories = Repositories()
        let homeManager = await makeHomeManager(repositories)
        await homeManager.loadCurrentStates(timeout: .seconds(2))
        await repositories.block()
        await homeManager.addEntityHistory(EntityStorageItem(key: FunctionQuery(.init(room: "Kueche", device: "Motion"), kind: .lightSensor).testKey,
                                                             illuminance: .init(value: 5, unit: .lux)))
        let moving = EntityStorageItem(key: motion.motionSensorQuery.testKey, motionDetected: true)
        await homeManager.addEntityHistory(moving)

        let automation = MotionAtNight("motion", motionSensors: [motion], lightSensor: motion, lights: [light], minBrightness: 0.1)

        let triggers = try await Decision.$isRunning.withValue(true) { try await automation.shouldTrigger(with: .change(entity: moving), using: homeManager) }
        #expect(triggers)
        #expect(await repositories.callsAfterStart == 0)
    }

    @Test("The last command per radiator is loaded from the journal at start")
    func lastCommandPerRadiator() async throws {
        let store = InMemoryJournalStore()
        let earlier = ActionLogItem(timestamp: now.addingTimeInterval(-600), action: .setHeating(radiator.heatingQuery.testKey, active: false), reason: .window)
        let older = ActionLogItem(timestamp: now.addingTimeInterval(-1_200), action: .setHeating(radiator.heatingQuery.testKey, active: true), reason: .plan)
        try await store.addCommand(older)
        try await store.addCommand(earlier)
        let repositories = Repositories()
        let homeManager = await makeHomeManager(repositories, journal: Journal(store: store))
        await homeManager.loadCurrentStates(timeout: .seconds(2))
        await repositories.block()

        let loaded = try #require(await homeManager.lastHeatingWrite(of: radiator.heatingQuery.testKey.function.unwrapped))
        #expect(loaded.id == earlier.id)
        #expect(loaded.isActive == false)
        #expect(loaded.reason == .window)
    }

    @Test("The readings of the window survive a restart")
    func readingsLoadedAtStart() async throws {
        let stored = MockStorageRepository(items: [
            EntityStorageItem(key: roomSensor.testKey, timestamp: Date().addingTimeInterval(-25 * 60), temperatureInC: Measurement(value: 18, unit: .celsius)),
            EntityStorageItem(key: roomSensor.testKey, timestamp: Date().addingTimeInterval(-60), temperatureInC: Measurement(value: 19.5, unit: .celsius))
        ])
        let homeManager = await HomeManager(getAdapter: { nil },
                                            storageRepo: stored,
                                            notificationSender: MockNotificationSender(),
                                            location: Location(latitude: 0, longitude: 0),
                                            directory: testDirectory(roomSensor),
                                            retryTicks: AsyncStream { _ in })
        await homeManager.loadCurrentStates(timeout: .seconds(2))

        let history = await homeManager.getEntityHistory(with: roomSensor, since: Date().addingTimeInterval(-30 * 60))

        #expect(history.compactMap { $0.temperatureInC?.value } == [19.5, 18])
    }

    @Test("The readings of the window are available from memory, newest first")
    func readingsFromMemory() async throws {
        let repositories = Repositories()
        let homeManager = await makeHomeManager(repositories)
        await homeManager.loadCurrentStates(timeout: .seconds(2))
        await repositories.block()
        for (value, minutesAgo) in [(18.0, 50.0), (18.5, 20.0), (19.2, 0.0)] {
            let reading = EntityStorageItem(key: roomSensor.testKey,
                                            timestamp: now.addingTimeInterval(-minutesAgo * 60),
                                            temperatureInC: Measurement(value: value, unit: .celsius))
            await homeManager.addEntityHistory(reading)
        }

        let history = await Decision.$isRunning.withValue(true) { await homeManager.getEntityHistory(with: roomSensor, since: now.addingTimeInterval(-30 * 60)) }

        #expect(history.compactMap { $0.temperatureInC?.value } == [19.2, 18.5])
        #expect(await repositories.callsAfterStart == 0)
    }
}

private extension HomeEvent {
    var item: EntityStorageItem {
        if case .change(let reading) = self { return reading.item }
        return EntityStorageItem(key: testFireplaceRoom.stateQuery.testKey)
    }
}
