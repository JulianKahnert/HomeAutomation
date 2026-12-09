//
//  StoragePolicyTests.swift
//  HomeAutomation
//

import Foundation
import HAApplicationLayer
import HAImplementations
@testable import HAModels
@testable import ServerKit
import Testing

struct StoragePolicyTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000 + 1_234) // not on an hour boundary

    // MARK: - rule table

    private func rule(_ type: CharacteristicsType) -> ValueDescriptor.StorageRule {
        ValueDescriptor.descriptor(for: type).storage
    }

    @Test(arguments: [CharacteristicsType.temperatureSensor, .targetTemperature, .heatingMode, .valvePosition, .temperatureCalibration, .heating, .valve,
                      .relativeHumiditySensor, .contactSensor, .lock, .motionSensor, .switcher,
                      .brightness, .colorTemperature, .color, .airQualitySensor, .pmDensitySensor, .energyPrice,
                      .heatingSetPoint, .hotWaterTemperature, .waterPressure])
    func keepsRawForeverWithoutRollupOrDeadBand(_ type: CharacteristicsType) {
        #expect(rule(type).rawRetentionDays == nil)
        #expect(rule(type).hourlyRollup == false)
        #expect(rule(type).deadBand == nil)
    }

    @Test func meterReadingsAndThePriceKeepTheirUnitNextToTheirStorageRule() {
        #expect(ValueDescriptor.descriptor(for: .gasMeterReading).unit == UnitVolume.cubicMeters)
        #expect(ValueDescriptor.descriptor(for: .electricityImportReading).unit == UnitEnergy.kilowattHours)
        #expect(ValueDescriptor.descriptor(for: .energyPrice).unit == UnitEnergyPrice.eurosPerKilowattHour)
    }

    @Test func gasMeterReadingKeepsRaw90DaysRollsUpHourlyWithoutDeadBandAndRejectsNegatives() {
        let gas = rule(.gasMeterReading)
        #expect(gas.rawRetentionDays == 90)
        #expect(gas.hourlyRollup)
        #expect(gas.deadBand == nil)
        #expect(gas.validRange?.contains(0) == true)
        #expect(gas.validRange?.contains(44313.321) == true)
        #expect(gas.validRange?.contains(-0.001) == false)
    }

    @Test(arguments: [CharacteristicsType.lightSensor, .carbonDioxideSensorId])
    func rollsUpLuxAndCO2HourlyAfter90Days(_ type: CharacteristicsType) {
        #expect(rule(type).rawRetentionDays == 90)
        #expect(rule(type).hourlyRollup)
    }

    @Test func co2HasDeadBandAndTreatsZeroAsError() throws {
        let co2 = rule(.carbonDioxideSensorId)
        #expect(co2.deadBand?.absoluteChange == 25)
        #expect(co2.deadBand?.maxInterval == .minutes(15))
        let range = try #require(co2.validRange)
        #expect(!range.contains(0))
        #expect(range.contains(420))
        #expect(rule(.lightSensor).validRange?.contains(0) == true)
    }

    @Test func batteryStoresOnlyChangesOfAPercentagePoint() throws {
        let band = try #require(rule(.batterySensor).deadBand)
        #expect(band.absoluteChange == 1)
        let last = (value: 80.0, timestamp: now)
        #expect(!band.shouldStore(80, at: now.addingTimeInterval(3 * 3600), lastStored: last))
        #expect(!band.shouldStore(80.4, at: now.addingTimeInterval(3 * 3600), lastStored: last))
        #expect(band.shouldStore(79, at: now.addingTimeInterval(3 * 3600), lastStored: last))
        #expect(rule(.batterySensor).hourlyRollup == false)
        #expect(rule(.batterySensor).rawRetentionDays == nil)
    }

    @Test(arguments: CharacteristicsType.allCases)
    func aRollupNeedsARetention(_ type: CharacteristicsType) {
        if rule(type).hourlyRollup {
            #expect(rule(type).rawRetentionDays != nil)
        }
    }

    // MARK: - dead band

    @Test func deadBandStoresOnlyLargeChangesOrAfterMaxInterval() throws {
        let band = try #require(rule(.carbonDioxideSensorId).deadBand)
        let last = (value: 800.0, timestamp: now)
        #expect(band.shouldStore(800, at: now, lastStored: nil))
        #expect(!band.shouldStore(824, at: now.addingTimeInterval(60), lastStored: last))
        #expect(!band.shouldStore(776.5, at: now.addingTimeInterval(60), lastStored: last))
        #expect(band.shouldStore(825, at: now.addingTimeInterval(60), lastStored: last))
        #expect(band.shouldStore(775, at: now.addingTimeInterval(60), lastStored: last))
        #expect(!band.shouldStore(800, at: now.addingTimeInterval(14 * 60 + 59), lastStored: last))
        #expect(band.shouldStore(800, at: now.addingTimeInterval(15 * 60), lastStored: last))
        #expect(band.shouldStore(0, at: now.addingTimeInterval(1), lastStored: last))
    }

    // MARK: - cleanup and rollup selection

    @Test func cleanupDeletesNoTypeThatIsKeptForeverOrRolledUp() {
        let types = StoragePolicy.cleanupCutoffs(now: now).map(\.type)
        // Today every type without a rollup is kept forever, so the cleanup deletes no entity rows.
        #expect(types.isEmpty)
    }

    @Test func rollupSelectsLuxAndCO2WithAnHourAlignedCutoff90DaysBack() throws {
        let targets = StoragePolicy.rollupCutoffs(now: now)
        #expect(Set(targets.map(\.type)) == [.lightSensor, .carbonDioxideSensorId, .gasMeterReading, .electricityImportReading, .electricityExportReading])
        let co2 = try #require(targets.first { $0.type == .carbonDioxideSensorId })
        #expect(co2.before.timeIntervalSince1970.truncatingRemainder(dividingBy: 3600) == 0)
        let exact = now.addingTimeInterval(-90 * 86_400)
        #expect(co2.before <= exact)
        #expect(exact.timeIntervalSince(co2.before) < 3600)
    }

    @Test func upkeepStepsDeleteOldJournalEntriesAndCondenseLuxAndCO2() async throws {
        let store = RecordingRetentionStore()
        let runs = RecordingRunDeleter()
        let upkeep = DatabaseStorageUpkeep(entities: store,
                                           journal: Journal(store: runs),
                                           noisyEntityWarner: NoisyEntityWarner(notificationSender: RecordingNotificationSender()))

        try await upkeep.perform(.cleanup, now: now)
        try await upkeep.perform(.rollup, now: now)
        try await upkeep.perform(.journal, now: now)

        #expect(await store.deletedTypes.isEmpty)
        #expect(Set(await store.rolledUpTypes) == [.lightSensor, .carbonDioxideSensorId, .gasMeterReading, .electricityImportReading, .electricityExportReading])
        #expect(await runs.deletedBefore == [now.addingTimeInterval(-30 * 86_400)])
    }

    @Test func cleanupAutomationDeletesJournalEntriesOlderThan30DaysAndKeepsNewerOnes() async throws {
        let store = InMemoryJournalStore()
        let journal = Journal(store: store)
        let now = Date()
        let trigger = AutomationTrigger(kind: .serverStart, key: nil, summary: "Server start")
        let oldRun = AutomationRun(automationName: "Old", startedAt: now.addingTimeInterval(-31 * 86_400), trigger: trigger, outcome: .completed)
        let newRun = AutomationRun(automationName: "New", startedAt: now.addingTimeInterval(-29 * 86_400), trigger: trigger, outcome: .completed)
        try await store.add(oldRun)
        try await store.add(newRun)
        try await store.addPush(JournalPush(timestamp: now.addingTimeInterval(-31 * 86_400), runId: oldRun.id, title: "Old", message: "", pushId: "old"))
        try await store.addPush(JournalPush(timestamp: now.addingTimeInterval(-29 * 86_400), runId: newRun.id, title: "New", message: "", pushId: "new"))
        let homeManager = await HomeManager(getAdapter: { nil },
                                            storageRepo: MemoryStorage(),
                                            notificationSender: SilentSender(),
                                            location: Location(latitude: 0, longitude: 0),
                                            journal: journal,
                                            storageUpkeep: DatabaseStorageUpkeep(entities: RecordingRetentionStore(),
                                                                                 journal: journal,
                                                                                 noisyEntityWarner: NoisyEntityWarner(notificationSender: RecordingNotificationSender())))

        try await AutomationRunContext.$event.withValue(.serverStarted) {
            try await DatabaseCleanup().execute(using: homeManager)
        }

        #expect(try await store.latestRuns(since: .distantPast, limit: 10).map(\.automationName) == ["New"])
        #expect(try await store.pushes(runId: nil).map(\.pushId) == ["new"])
    }

    // MARK: - noise guard

    @Test func warnsOncePerNoisyEntityAndDay() async throws {
        let store = RecordingRetentionStore(counts: [
            EntityRowCount(level: "function", ownerId: UUID(), characteristicType: "carbonDioxideSensorId", rows: 23_000),
            EntityRowCount(level: "function", ownerId: UUID(), characteristicType: "someFutureType", rows: 6_000)
        ])
        let sender = RecordingNotificationSender()
        let warner = NoisyEntityWarner(notificationSender: sender)

        try await warner.check(store, now: now)
        try await warner.check(store, now: now.addingTimeInterval(23 * 3600))
        #expect(await sender.ids.count == 2)
        #expect(await store.countQueries.first?.limit == 5_000)
        #expect(await store.countQueries.first?.since == now.addingTimeInterval(-86_400))
        let message = try #require(await sender.messages.first)
        #expect(message.contains("23000") && message.contains("dead band"))

        try await warner.check(store, now: now.addingTimeInterval(24 * 3600))
        #expect(await sender.ids.count == 4)
        #expect(Set(await sender.ids).count == 2)
    }
}

private actor RecordingRetentionStore: EntityRetentionStore {
    private let counts: [EntityRowCount]
    private(set) var deletedTypes: [CharacteristicsType] = []
    private(set) var rolledUpTypes: [CharacteristicsType] = []
    private(set) var countQueries: [(limit: Int, since: Date)] = []

    init(counts: [EntityRowCount] = []) {
        self.counts = counts
    }

    func deleteEntries(ofType type: CharacteristicsType, olderThan date: Date) async throws {
        deletedTypes.append(type)
    }

    func rollUpHourly(type: CharacteristicsType, validRange: ClosedRange<Double>?, olderThan date: Date) async throws {
        rolledUpTypes.append(type)
    }

    func entitiesWithRowCount(above limit: Int, since date: Date) async throws -> [EntityRowCount] {
        countQueries.append((limit, date))
        return counts.filter { $0.rows > limit }
    }
}

private actor RecordingNotificationSender: NotificationSender {
    private(set) var ids: [String] = []
    private(set) var messages: [String] = []

    func retractNotification(id: String) async throws {}

    func sendNotification(title: String, message: String, id: String, category: String?, interruptionLevel: InterruptionLevel?) async throws {
        ids.append(id)
        messages.append(message)
    }

    func startOrUpdateLiveActivity<ContentState: Encodable & Sendable>(contentState: ContentState, activityName: String, options: LiveActivityOptions) async {}
    func endAllLiveActivities<ContentState: Encodable & Sendable>(ofActivityType activityType: String, finalContentState: ContentState) async {}
}

private actor RecordingRunDeleter: JournalStore {
    private(set) var deletedBefore: [Date] = []

    func add(_ run: AutomationRun) async throws {}
    func finish(_ id: UUID, outcome: AutomationRun.Outcome, endedAt: Date, errorDescription: String?) async throws {}
    func runs(for automationName: String, startDate: Date?, endDate: Date?, limit: Int) async throws -> [AutomationRun] { [] }
    func latestRuns(since date: Date, limit: Int) async throws -> [AutomationRun] { [] }
    func latestRunPerAutomation() async throws -> [String: AutomationRun] { [:] }
    func markRunningAsInterrupted() async throws {}
    func addCommand(_ command: ActionLogItem) async throws {}
    func setCommandStatus(_ id: UUID, to status: ActionLogItem.Status) async throws {}
    func commands(limit: Int?, runId: UUID?) async throws -> [ActionLogItem] { [] }
    func heatingWrites(functions: Set<FunctionID>, startDate: Date?, endDate: Date?) async throws -> [ActionLogItem] { [] }
    func lastHeatingWrites() async throws -> [ActionLogItem] { [] }
    func addPush(_ push: JournalPush) async throws {}
    func pushes(runId: UUID?) async throws -> [JournalPush] { [] }
    func deleteEntries(olderThan date: Date) async throws {
        deletedBefore.append(date)
    }
}
