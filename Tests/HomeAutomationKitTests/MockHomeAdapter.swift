//
//  MockHomeAdapter.swift
//
//
//  Created by Julian Kahnert on 02.07.24.
//

import Distributed
import Foundation
import HAModels
import Logging

@HomeManagerActor
final class MockHomeAdapter: @unchecked Sendable, HomeManagable {

    let entityStream: AsyncStream<EntityStorageItem>
    let entityStreamContinuation: AsyncStream<EntityStorageItem>.Continuation

    var storageItems: [EntityStorageItem] = []
    var health = HomeKitHealth.healthy
    /// Every upkeep step the facade was asked to run.
    var upkeepSteps: [StorageUpkeepStep] = []
    private let log = Logger(label: "MockHomeAdapter")
    private var traceMap: [String: Int] = [:]
    /// Every action `perform` ran, with the heating context it ran in.
    var performedActions: [(action: HomeManagableAction, heating: HeatingWriteReason?)] = []
    /// Every action `perform` ran, in order, for a test that waits for one; it has a single reader.
    let performedActionStream: AsyncStream<HomeManagableAction>
    private let performedActionContinuation: AsyncStream<HomeManagableAction>.Continuation

    init() {
        let (entityStream, entityStreamContinuation) = AsyncStream.makeStream(of: EntityStorageItem.self, bufferingPolicy: .unbounded)
        self.entityStream = entityStream
        self.entityStreamContinuation = entityStreamContinuation
        (performedActionStream, performedActionContinuation) = AsyncStream.makeStream(of: HomeManagableAction.self)
    }

    func perform(_ action: HomeManagableAction) async {

        let item = storageItems.first(where: { $0.entityId == action.entityId })
        performedActions.append((action, HeatingWriteContext.current))
        performedActionContinuation.yield(action)
        if let reason = HeatingWriteContext.current {
            let write = ActionLogItem(action: action, reason: reason)
            if write.isExecutedHeatingWrite { heatingWrites.append(write) }
        }

        switch action {
        case .turnOn:
            guard let item = try? item.get(with: log) else { break }
            let newItem = EntityStorageItem(entityId: item.entityId, timestamp: item.timestamp, isDeviceOn: true)
            storageItems.append(newItem)
             entityStreamContinuation.yield(newItem)
        case .turnOff:
            guard let item = try? item.get(with: log) else { break }
            let newItem = EntityStorageItem(entityId: item.entityId, timestamp: item.timestamp, isDeviceOn: false)
            storageItems.append(newItem)
        case .setBrightness:
            break
        case .setColorTemperature:
            break
        case .setRGB:
            break
        case .lockDoor:
            guard let item = try? item.get(with: log) else { break }
            let newItem = EntityStorageItem(entityId: item.entityId, timestamp: item.timestamp, isDoorLocked: true)
            storageItems.append(newItem)
        case .addEntityToScene:
            break
        case .setHeating(let id, let active):
            storageItems.append(EntityStorageItem(entityId: id, isHeaterActive: active))
        case .setValve:
            break
        case .setTargetTemperature(let id, let celsius):
            storageItems.append(EntityStorageItem(entityId: id, targetTemperatureInC: celsius))
        }

        let actionString: String
        switch action {
        case .turnOn:
            actionString = "turnOn"
        case .turnOff:
            actionString = "turnOff"
        case .setBrightness:
            actionString = "setBrightness"
        case .setColorTemperature:
            actionString = "setColorTemperature"
        case .setRGB:
            actionString = "setRGB"
        case .lockDoor:
            actionString = "lockDoor"
        case .addEntityToScene:
            actionString = "addEntityToScene"
        case .setHeating:
            actionString = "setHeating"
        case .setValve:
            actionString = "setValve"
        case .setTargetTemperature:
            actionString = "setTargetTemperature"
        }

        traceMap["action.\(actionString)", default: 0] += 1
    }

    func setUsedEntityIds(_ entityIds: Set<HAModels.EntityId>) async {
        traceMap["setUsedEntityIds.count:\(entityIds.count)", default: 0] += 1
    }

    /// How often `perform` ran an action, by the action's name, e.g. `"setBrightness"`.
    func actionCount(_ actionName: String) -> Int {
        traceMap["action.\(actionName)", default: 0]
    }

    func getSortedTraceMap() -> Set<String> {
        let items = traceMap.sorted { $0.key < $1.key }
            .map { "\($0.key): \($0.value)" }
        return Set(items)
    }

    func trigger(scene sceneName: String) async {
    }

    func getCurrentEntity(with entityId: EntityId) async throws -> EntityStorageItem {
        guard let item = storageItems.last(where: { $0.entityId == entityId }) else {
            throw OptionalError.notFound
        }
        return item
    }

    /// The writes the server made to radiators: seeded by a test, and every action `perform` ran in a heating context.
    var heatingWrites: [ActionLogItem] = []

    func lastHeatingWrite(of radiator: EntityId) async -> ActionLogItem? {
        heatingWrites.last { $0.placeId == radiator.placeId && $0.entityId.name == radiator.name }
    }

    /// The mock never fails a command, so nothing waits to be sent again.
    func queuedRetry(of entityId: EntityId) async -> HomeManagableAction? { nil }

    /// The fireplace as a test seeds and reads it: the states of `Fireplace.stateId`, oldest first.
    var fireplaceSwitches: [FireplaceSwitch] {
        get {
            storageItems.filter { $0.entityId == Fireplace.stateId }.compactMap { item in item.isDeviceOn.map { FireplaceSwitch(timestamp: item.timestamp, isOn: $0) } }
        }
        set {
            storageItems.removeAll { $0.entityId == Fireplace.stateId }
            storageItems += newValue.map { EntityStorageItem(entityId: Fireplace.stateId, timestamp: $0.timestamp, isDeviceOn: $0.isOn) }
        }
    }

    func knownEntityIds() async throws -> Set<EntityId> { Set(storageItems.map(\.entityId)) }

    func listThermostats() async throws -> [Thermostat] { [] }

    func readThermostat(_ thermostat: Thermostat) async throws -> [EntityStorageItem] { [] }

    func getAllEntitiesLive() async throws -> [EntityStorageItem] {
        return storageItems
    }

    @discardableResult
    func addEntityHistory(_ item: EntityStorageItem) async -> Bool {
        let didChange: Bool
        if var knownItem = storageItems.last(where: { $0.entityId == item.entityId }) {
            knownItem.timestamp = item.timestamp
            didChange = knownItem != item
        } else {
            didChange = true
        }

        storageItems.append(item)
        return didChange
    }

    func getLocation() async -> Location {
        return Location(latitude: 0, longitude: 0)
    }

    private(set) var sentNotificationTitles: [String] = []

    /// The notifications `deliver` was asked to send.
    private(set) var sentNotifications: [(title: String, message: String, id: String, category: String?)] = []

    /// The Live Activity starts and updates `deliver` was asked to send.
    private(set) var sentLiveActivities: [(contentState: any Encodable & Sendable, activityName: String, options: LiveActivityOptions)] = []
    /// The activity types `deliver` was asked to end.
    private(set) var endedLiveActivities: [String] = []
    /// The alerts of the Live Activity updates `deliver` was asked to send.
    var liveActivityAlerts: [LiveActivityOptions.Alert] { sentLiveActivities.compactMap(\.options.alert) }

    func deliver(_ delivery: Delivery) async {
        switch delivery {
        case let .push(title, message, id, category):
            sentNotificationTitles.append(title)
            sentNotifications.append((title, message, id, category))
            notificationDates[id] = Date()
        case let .liveActivity(contentState, activityName, options):
            sentLiveActivities.append((contentState, activityName, options))
        case .endLiveActivities(let activityType, _):
            endedLiveActivities.append(activityType)
        }
    }

    /// When a notification with this id was last sent; a test sets it to place a push in the past.
    var notificationDates: [String: Date] = [:]

    func lastReports() async -> [String: Date] { [:] }

    /// Server-owned states reported by an automation under test, with the origin they were reported with.
    func reportState(_ entityId: EntityId, value: Value, origin: Origin, ifCurrent: @Sendable (EntityStorageItem?) -> Bool) async throws -> StateChange? {
        // like `HomeManager`: a superseded (cancelled) run cannot report
        try Task.checkCancellation()
        guard entityId.isServerOwned else { throw ReportError.notServerOwned(entityId) }
        guard let item = EntityStorageItem(entityId: entityId, value: value, origin: origin) else {
            throw ReportError.valueDoesNotFit(entityId)
        }
        let current = storageItems.last { $0.entityId == entityId }
        guard ifCurrent(current) else { return nil }
        // like `HomeManager`: a value-identical replay changes nothing
        guard current?.value != item.value else { return current.flatMap { StateChange(item: $0, changed: false) } }
        let changed = await addEntityHistory(item)
        return StateChange(item: item, changed: changed)
    }

    func states(of type: CharacteristicsType) async -> [EntityStorageItem] {
        var latest: [EntityId: EntityStorageItem] = [:]
        for item in storageItems { latest[item.entityId] = item }
        return latest.values.filter { $0.entityId.characteristicType == type }
    }

    /// When each entity last reported, for a test that places a report in the past.
    var lastReports: [EntityId: Date] = [:]

    func lastReport(of entityId: EntityId) async -> Date? { lastReports[entityId] }

    func lastNotificationDate(id: String) async -> Date? {
        notificationDates[id]
    }

    func getEntityHistory(with entityId: EntityId, since: Date) async -> [EntityStorageItem] {
        storageItems.filter { $0.entityId == entityId && $0.timestamp >= since }.sorted { $0.timestamp > $1.timestamp }
    }

    func getFullEntityHistory(with entityId: EntityId, limit: Int) async -> [EntityStorageItem] {
        Array(storageItems.filter { $0.entityId == entityId }.sorted { $0.timestamp > $1.timestamp }.prefix(limit))
    }

    func performStorageUpkeep(_ step: StorageUpkeepStep, now: Date) async throws {
        upkeepSteps.append(step)
    }

    func homeKitHealth() async -> HomeKitHealth {
        health
    }
}

/// One state of the fireplace entity, for tests.
struct FireplaceSwitch: Equatable {
    let timestamp: Date
    let isOn: Bool
}
