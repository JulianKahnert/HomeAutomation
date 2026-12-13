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

        let item = storageItems.first(where: { $0.key == action.key })
        performedActions.append((action, HeatingWriteContext.current))
        performedActionContinuation.yield(action)
        if let reason = HeatingWriteContext.current {
            let write = ActionLogItem(action: action, reason: reason)
            if write.isExecutedHeatingWrite { heatingWrites.append(write) }
        }

        switch action {
        case .turnOn:
            guard let item = try? item.get(with: log) else { break }
            let newItem = EntityStorageItem(key: item.key, timestamp: item.timestamp, isDeviceOn: true)
            storageItems.append(newItem)
             entityStreamContinuation.yield(newItem)
        case .turnOff:
            guard let item = try? item.get(with: log) else { break }
            let newItem = EntityStorageItem(key: item.key, timestamp: item.timestamp, isDeviceOn: false)
            storageItems.append(newItem)
        case .setBrightness:
            break
        case .setColorTemperature:
            break
        case .setRGB:
            break
        case .lockDoor:
            guard let item = try? item.get(with: log) else { break }
            let newItem = EntityStorageItem(key: item.key, timestamp: item.timestamp, isDoorLocked: true)
            storageItems.append(newItem)
        case .addEntityToScene:
            break
        case .setHeating(let id, let active):
            storageItems.append(EntityStorageItem(key: id, isHeaterActive: active))
        case .setValve:
            break
        case .setTargetTemperature(let id, let celsius):
            storageItems.append(EntityStorageItem(key: id, targetTemperatureInC: celsius))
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

    func getCurrentEntity(with key: PropertyKey) async throws -> EntityStorageItem {
        guard let item = storageItems.last(where: { $0.key == key }) else {
            throw OptionalError.notFound
        }
        return item
    }

    /// The writes the server made to radiators: seeded by a test, and every action `perform` ran in a heating context.
    var heatingWrites: [ActionLogItem] = []

    func lastHeatingWrite(of radiator: FunctionID) async -> ActionLogItem? {
        heatingWrites.last { $0.function == radiator }
    }

    /// The mock never fails a command, so nothing waits to be sent again.
    func queuedRetry(of key: PropertyKey) async -> HomeManagableAction? { nil }

    /// The fireplace of the room `fireplaceRoom` as a test seeds and reads it: its states, oldest first.
    var fireplaceRoom = testFireplaceRoom
    var fireplaceSwitches: [FireplaceSwitch] {
        get {
            let key = fireplaceRoom.stateQuery.testKey
            return storageItems.filter { $0.key == key }.compactMap { item in item.isFireplaceOn.map { FireplaceSwitch(timestamp: item.timestamp, isOn: $0) } }
        }
        set {
            let key = fireplaceRoom.stateQuery.testKey
            storageItems.removeAll { $0.key == key }
            storageItems += newValue.map { EntityStorageItem(key: key, timestamp: $0.timestamp, isFireplaceOn: $0.isOn) }
        }
    }

    /// The directory of the test: the properties its devices have, by where they stand. A test registers a device or an
    /// automation (`register(_:)`); once a test registers anything, whatever is not registered does not exist for a query; a test that
    /// registers nothing gets the property each query names.
    var directory: [FunctionEntry] = []
    private var registered: [Any] = []

    /// Puts every query of the given devices or automations into the directory, as one property each.
    func register(_ values: Any...) {
        registered += values
        for value in values {
            for query in FunctionQuery.all(in: value) where query.kind.serverOwnedLevel == nil && !directory.contains(where: { $0.key == query.testKey }) {
                directory.append(FunctionEntry(key: query.testKey, place: query.testPlace))
            }
        }
    }

    func resolve(_ query: FunctionQuery) async -> [PropertyKey] {
        if query.kind.serverOwnedLevel != nil { return [query.testKey] }
        // a test that registered nothing has the properties its queries name, one each, where they say they are
        if directory.isEmpty { return [query.testKey] }
        return directory.filter { query.matches(place: $0.place, type: $0.type) }.map(\.key)
    }

    func place(of key: PropertyKey) async -> Place? {
        if case .function = key.owner, !directory.isEmpty { return directory.first { $0.key == key }?.place }
        return key.testPlace
    }

    func homeID(named name: HomeName) async -> HomeID? { TestIDs.shared.homeID(name) }

    func roomID(home: HomeName, room: RoomName) async -> RoomID? { TestIDs.shared.roomID(home: home, room: room) }

    /// The kinds a query automation asked for, in order, and the items reported with an origin.
    private(set) var queriedKinds: [[CharacteristicsType]] = []
    private(set) var fed: [(item: EntityStorageItem, origin: Origin)] = []
    /// What `query(_:origin:)` answers.
    var queryAnswer: [EntityStorageItem] = []

    func query(_ kinds: [CharacteristicsType], origin: Origin) async throws -> Int {
        queriedKinds.append(kinds)
        for item in queryAnswer where kinds.contains(item.key.type) { await feed(item, origin: origin) }
        return queryAnswer.count
    }

    func feed(_ item: EntityStorageItem, origin: Origin) async {
        fed.append((item, origin))
    }

    /// The thermostats a query of valves finds, and what reading each gives.
    var thermostats: [Thermostat] = []
    var thermostatItems: [Thermostat: [EntityStorageItem]] = [:]

    func listThermostats() async throws -> [Thermostat] { thermostats }

    func readThermostat(_ thermostat: Thermostat) async throws -> [EntityStorageItem] {
        guard let items = thermostatItems[thermostat] else { throw OptionalError.notFound }
        return items
    }

    func getAllEntitiesLive() async throws -> [EntityStorageItem] {
        return storageItems
    }

    @discardableResult
    func addEntityHistory(_ item: EntityStorageItem) async -> Bool {
        let didChange: Bool
        if var knownItem = storageItems.last(where: { $0.key == item.key }) {
            knownItem.timestamp = item.timestamp
            didChange = knownItem != item
        } else {
            didChange = true
        }

        storageItems.append(item)
        return didChange
    }

    func getLocation(of home: HomeName) async -> Location? {
        return Location(latitude: 0, longitude: 0)
    }

    private(set) var sentNotificationTitles: [String] = []

    /// The notifications `deliver` was asked to send.
    private(set) var sentNotifications: [(title: String, message: String, id: String, category: String?)] = []
    /// Per sent notification, its interruption level.
    private(set) var sentInterruptionLevels: [InterruptionLevel?] = []
    /// The ids `deliver` was asked to retract from the phones.
    private(set) var retractedNotificationIds: [String] = []

    /// The Live Activity starts and updates `deliver` was asked to send.
    private(set) var sentLiveActivities: [(contentState: any Encodable & Sendable, activityName: String, options: LiveActivityOptions)] = []
    /// The activity types `deliver` was asked to end.
    private(set) var endedLiveActivities: [String] = []
    /// The alerts of the Live Activity updates `deliver` was asked to send.
    var liveActivityAlerts: [LiveActivityOptions.Alert] { sentLiveActivities.compactMap(\.options.alert) }

    func deliver(_ delivery: Delivery) async {
        switch delivery {
        case .retract(let id):
            retractedNotificationIds.append(id)
        case let .push(title, message, id, category, interruptionLevel):
            sentInterruptionLevels.append(interruptionLevel)
            sentNotificationTitles.append(title)
            sentNotifications.append((title, message, id, category))
            notificationDates[id] = Date()
        case let .liveActivity(contentState, activityName, options, id):
            sentLiveActivities.append((contentState, activityName, options))
            if let id {
                notificationDates[id] = Date()
            }
        case .endLiveActivities(let activityType, _):
            endedLiveActivities.append(activityType)
        }
    }

    /// When a notification with this id was last sent; a test sets it to place a push in the past.
    var notificationDates: [String: Date] = [:]

    func lastReports() async -> [String: Date] { [:] }

    /// Server-owned states reported by an automation under test, with the origin they were reported with.
    func reportState(_ key: PropertyKey, value: Value, origin: Origin, at timestamp: Date?, ifCurrent: @Sendable (EntityStorageItem?) -> Bool) async throws -> StateChange? {
        // like `HomeManager`: a superseded (cancelled) run cannot report
        try Task.checkCancellation()
        guard key.isServerOwned else { throw ReportError.notServerOwned(key) }
        guard let item = EntityStorageItem(key: key, timestamp: timestamp ?? Date(), value: value, origin: origin) else {
            throw ReportError.valueDoesNotFit(key)
        }
        let current = storageItems.last { $0.key == key }
        guard ifCurrent(current) else { return nil }
        // like `HomeManager`: a value that is not newer than the state is a replay
        if let timestamp, let current, timestamp <= current.timestamp { return StateChange(item: current, changed: false) }
        // like `HomeManager`: a value-identical replay changes nothing
        guard current?.value != item.value else { return current.flatMap { StateChange(item: $0, changed: false) } }
        let changed = await addEntityHistory(item)
        return StateChange(item: item, changed: changed)
    }

    func states(of type: CharacteristicsType) async -> [EntityStorageItem] {
        var latest: [PropertyKey: EntityStorageItem] = [:]
        for item in storageItems { latest[item.key] = item }
        return latest.values.filter { $0.key.type == type }
    }

    /// When each entity last reported, for a test that places a report in the past.
    var lastReports: [PropertyKey: Date] = [:]

    func lastReport(of key: PropertyKey) async -> Date? { lastReports[key] }

    func getCurrentEntities(with keys: [PropertyKey]) async -> [EntityStorageItem] {
        keys.compactMap { key in storageItems.last { $0.key == key } }
    }

    func lastReport(ofAny keys: [PropertyKey]) async -> Date? { keys.compactMap { lastReports[$0] }.max() }

    func getEntityHistory(with keys: [PropertyKey], since: Date) async -> [EntityStorageItem] {
        storageItems.filter { keys.contains($0.key) && $0.timestamp >= since }.sorted { $0.timestamp > $1.timestamp }
    }

    func getFullEntityHistory(with keys: [PropertyKey], limit: Int) async -> [EntityStorageItem] {
        Array(storageItems.filter { keys.contains($0.key) }.sorted { $0.timestamp > $1.timestamp }.prefix(limit))
    }

    func lastHeatingWrite(ofAny functions: [FunctionID]) async -> ActionLogItem? {
        heatingWrites.last { write in write.function.map(functions.contains) ?? false }
    }

    func queuedRetry(ofAny keys: [PropertyKey]) async -> HomeManagableAction? { nil }

    func lastNotificationDate(id: String) async -> Date? {
        notificationDates[id]
    }

    func getEntityHistory(with key: PropertyKey, since: Date) async -> [EntityStorageItem] {
        storageItems.filter { $0.key == key && $0.timestamp >= since }.sorted { $0.timestamp > $1.timestamp }
    }

    func getFullEntityHistory(with key: PropertyKey, limit: Int) async -> [EntityStorageItem] {
        Array(storageItems.filter { $0.key == key }.sorted { $0.timestamp > $1.timestamp }.prefix(limit))
    }

    func performStorageUpkeep(_ step: StorageUpkeepStep, now: Date) async throws {
        upkeepSteps.append(step)
    }

    func homeKitHealth() async -> HomeKitHealth {
        health
    }

    func alertHealth() async -> HomeKitHealth {
        health
    }
}

/// One state of the fireplace entity, for tests.
struct FireplaceSwitch: Equatable {
    let timestamp: Date
    let isOn: Bool
}

/// The fireplace room of the tests.
let testFireplaceRoom = FireplaceRoom(home: testHome, room: "Cellar")
