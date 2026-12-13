//
//  HomeManagable.swift
//  
//
//  Created by Julian Kahnert on 03.07.24.
//

import Foundation
import Logging
import Shared

private let log = Logger(label: "HomeManagable")

@globalActor
public actor HomeManagerActor: GlobalActor {
    public static let shared = HomeManagerActor()
}

@HomeManagerActor
public protocol HomeManagable: Sendable {
    func getCurrentEntity(with key: PropertyKey) async throws -> EntityStorageItem
    /// When each reporting source (an origin: `homekit`, `server` or a job name) last reported, a replay included.
    /// Memory only, so a source is missing after a restart until its first report.
    func lastReports() async -> [String: Date]
    /// When the entity last reported, a replay included; `nil` while unknown (after a restart until its first report).
    func lastReport(of key: PropertyKey) async -> Date?
    /// The changes of the entity the server holds in memory since `since` (the last 3 hours), newest first; a decision
    /// reads this, never the database. A longer history is ``getFullEntityHistory(with:limit:)``.
    func getEntityHistory(with key: PropertyKey, since: Date) async -> [EntityStorageItem]
    /// The last `limit` changes of the entity, newest first: the database's, joined with the memory's that may not be
    /// stored yet. Reads the database, so only a run that may wait for it (not `shouldTrigger`) calls it.
    func getFullEntityHistory(with key: PropertyKey, limit: Int) async -> [EntityStorageItem]
    /// The current states of the `keys` in one call; a key without a known state is left out.
    func getCurrentEntities(with keys: [PropertyKey]) async -> [EntityStorageItem]
    /// When the newest of the `keys` last reported; `nil` while none is known.
    func lastReport(ofAny keys: [PropertyKey]) async -> Date?
    /// The changes of all `keys` that the server holds in memory since `since`, newest first.
    func getEntityHistory(with keys: [PropertyKey], since: Date) async -> [EntityStorageItem]
    /// The last `limit` changes of all `keys` together, newest first, from one database read (the limit counts across
    /// the keys) joined with the memory's.
    func getFullEntityHistory(with keys: [PropertyKey], limit: Int) async -> [EntityStorageItem]
    /// The newest write that reached any of the radiators `functions`.
    func lastHeatingWrite(ofAny functions: [FunctionID]) async -> ActionLogItem?
    /// The command queued to be sent again for the first of `keys` that has one, `nil` when none waits.
    func queuedRetry(ofAny keys: [PropertyKey]) async -> HomeManagableAction?
    /// When a notification with this id was last sent by this server process; `nil` if none was since the start.
    func lastNotificationDate(id: String) async -> Date?
    /// The newest write that reached the radiator behind `radiator` (whatever the characteristic), `nil` when there is none
    /// or the server does not record them.
    func lastHeatingWrite(of radiator: FunctionID) async -> ActionLogItem?
    /// The command queued to be sent again for `key` after it failed, `nil` when none waits.
    func queuedRetry(of key: PropertyKey) async -> HomeManagableAction?
    func getAllEntitiesLive() async throws -> [EntityStorageItem]
    /// The properties that fit `query` now, in the order of the directory; all of them count. Asked at every report and
    /// every command (ADR-010): no index is built, so the answer is never older than the last inventory.
    func resolve(_ query: FunctionQuery) async -> [PropertyKey]
    /// Where the property stands now; `nil` when the directory does not know it (a command that was queued before the
    /// device moved away names a property that is gone).
    func place(of key: PropertyKey) async -> Place?
    /// The identity of the home HomeKit calls `name`; `nil` while the directory does not know it.
    func homeID(named name: HomeName) async -> HomeID?
    /// The identity of the room `room` of `home`; `nil` while the directory does not know it.
    func roomID(home: HomeName, room: RoomName) async -> RoomID?
    /// Asks the adapter to read every readable property of `kinds` and reports each as a change with `origin`; a query
    /// automation does this on its schedule. Throws while the adapter is not connected.
    /// - Returns: How many values the adapter answered.
    @discardableResult
    func query(_ kinds: [CharacteristicsType], origin: Origin) async throws -> Int
    /// Reports an item that was read, not announced, as a change of the event stream with `origin`; the place is resolved
    /// from the directory, and an item of a property the directory does not know is dropped.
    func feed(_ item: EntityStorageItem, origin: Origin) async
    /// Asks the adapter which thermostats it can read; throws while the adapter is not connected.
    func listThermostats() async throws -> [Thermostat]
    /// Asks the adapter to read one thermostat: its valve position and offset as items. Does not store them.
    func readThermostat(_ thermostat: Thermostat) async throws -> [EntityStorageItem]
    /// - Returns: Whether the item carries new information, i.e. differs in value — not just in
    ///   timestamp — from the last known state of that entity.
    @discardableResult
    func addEntityHistory(_ item: EntityStorageItem) async -> Bool

    /// Reports a state the server keeps itself (a server-owned entity, glossary). Checks the value against the
    /// current state and sets it at once, so it holds before the event stream distributes it; stores it (history,
    /// API, restart) and, when it changed, yields an already checked `HomeEvent.change` with `origin`. A repeated
    /// value changes nothing and keeps the timestamp. A failing database does not undo the state. It is a report,
    /// not a command (ADR-003): devices stay with `perform`. Only counts as a sign of life for HomeKit with origin
    /// `homekit`, which it never has.
    /// - Parameters:
    ///   - key: A server-owned property: `key.isServerOwned` (a value of a room or a home, or the deadline of a function).
    ///   - value: Must fit the shape of the entity's value kind.
    ///   - origin: `server` (default), `app` or the name of a polling job (`Origin.job(_:)`).
    ///   - timestamp: When the value was measured (`nil`: now, when the report is recorded); the time of the change in the state and the history. A report whose
    ///     timestamp is not newer than the current state's is refused as a replay: it never overwrites a newer state.
    ///   - ifCurrent: A precondition on the entity's current state (`nil` while unknown). It is checked in the same
    ///     synchronous section that sets the state, so no other writer can change the entity between the check and
    ///     the write; read, decide and report in two calls and one can. When it returns `false` nothing is reported.
    /// - Returns: The state after the report, read in the same synchronous section that set it, with whether it
    ///   changed; `nil` when `ifCurrent` refused the report. The ``report(_:value:origin:ifCurrent:)`` extension
    ///   reduces it to the `changed` flag.
    /// - Throws: ``ReportError`` for a report that is refused: an entity that is not server-owned, a value that does
    ///   not fit the kind. That is a programmer error of the caller, not an outcome.
    func reportState(_ key: PropertyKey, value: Value, origin: Origin, at timestamp: Date?, ifCurrent: @Sendable (EntityStorageItem?) -> Bool) async throws -> StateChange?
    /// The current states of all entities of one characteristic type, in no particular order; from memory.
    func states(of type: CharacteristicsType) async -> [EntityStorageItem]

    func perform(_ action: HomeManagableAction) async
    func trigger(scene sceneName: String) async
    /// The location of `home` (weather, sunrise): the configuration names it at the home; `nil` for a home it does not name.
    func getLocation(of home: HomeName) async -> Location?
    /// Hands a push or Live Activity update over to the notification adapter. Deliveries leave in the order
    /// they were handed over, also when one send is slow; a failed send is logged, not thrown.
    func deliver(_ delivery: Delivery) async
    /// Whether the process works: HomeKit end to end, and no scheduled job `serverDegraded`. The one source of `GET /health`.
    func homeKitHealth() async -> HomeKitHealth
    /// Whether anything needs a human: everything ``homeKitHealth()`` says, plus every scheduled job that is `degraded`.
    /// The one source of the `HealthCheck` automation's ping; it never changes the answer of `/health`.
    func alertHealth() async -> HomeKitHealth
    /// Runs one step of the database upkeep (cleanup, rollup). A no-op where the host has no database upkeep.
    func performStorageUpkeep(_ step: StorageUpkeepStep, now: Date) async throws
}

/// Why a report was refused.
public enum ReportError: Error, Equatable {
    case notServerOwned(PropertyKey)
    case valueDoesNotFit(PropertyKey)
}

public extension HomeManagable {
    /// Like ``reportState(_:value:origin:ifCurrent:)``, reduced to whether the state changed (`false` for a replay or a
    /// refusal by `ifCurrent`).
    @discardableResult
    func report(_ key: PropertyKey, value: Value, origin: Origin, at timestamp: Date? = nil, ifCurrent: @Sendable (EntityStorageItem?) -> Bool) async throws -> Bool {
        try await reportState(key, value: value, origin: origin, at: timestamp, ifCurrent: ifCurrent)?.changed ?? false
    }

    /// Reports unconditionally, with origin `server` unless given.
    @discardableResult
    func report(_ key: PropertyKey, value: Value, origin: Origin = .server, at timestamp: Date? = nil) async throws -> Bool {
        try await report(key, value: value, origin: origin, at: timestamp, ifCurrent: { _ in true })
    }
}

/// A command to a device. `Target` says where it goes: a ``FunctionQuery`` in a configuration (``DeviceCommand``, every
/// function that fits is commanded), the key of one property once the server has resolved it (``HomeManagableAction``).
public enum SceneEntityCommand: Sendable, Codable, Equatable {
    case lockDoor
    // swiftlint:disable:next identifier_name - "on" is the Codable key in stored config JSON and used by the config repo
    case on
    case off
}

public enum DeviceAction<Target: Sendable & Codable & Equatable & Hashable>: CustomStringConvertible, Sendable, Codable, Equatable {
    public typealias SceneEntityAction = SceneEntityCommand
    case turnOn(Target)
    case turnOff(Target)
    case setBrightness(Target, Float)
    case setColorTemperature(Target, Float)
    case setRGB(Target, rgb: RGB)
    case lockDoor(Target)
    case addEntityToScene(Target, sceneName: String, targetValue: SceneEntityAction)
    case setHeating(Target, active: Bool)
    case setValve(Target, active: Bool)
    /// Writes the heating threshold of a radiator (`.targetTemperature`); rounded to 0.5 °C, the step of the Eve Thermo.
    case setTargetTemperature(Target, celsius: Double)

    public var description: String {
        switch self {
        case .turnOn:
            return "turnOn"
        case .turnOff:
            return "turnOff"
        case .setBrightness(_, let float):
            return "setBrightness(\(float))"
        case .setColorTemperature(_, let float):
            return "setColorTemperature(\(float))"
        case .setRGB(_, rgb: let rgb):
            return "setRGB(red: \(rgb.red), green: \(rgb.green), blue: \(rgb.blue)"
        case .lockDoor:
            return "lockDoor"
        case .addEntityToScene(_, let sceneName, let value):
            return "addEntityToScene(sceneName: \(sceneName) \(value))"
        case .setHeating(_, let active):
            return "setHeating(active: \(active))"
        case .setValve(_, let active):
            return "setValve(active: \(active))"
        case .setTargetTemperature(_, let celsius):
            return "setTargetTemperature(celsius: \(celsius))"
        }
    }

    public var target: Target {
        switch self {
        case .turnOn(let target):
            return target
        case .turnOff(let target):
            return target
        case .setBrightness(let target, _):
            return target
        case .setColorTemperature(let target, _):
            return target
        case .setRGB(let target, _):
            return target
        case .lockDoor(let target):
            return target
        case .addEntityToScene(let target, _, _):
            return target
        case .setHeating(let target, _):
            return target
        case .setValve(let target, _):
            return target
        case .setTargetTemperature(let target, _):
            return target
        }
    }

    /// The `actionName` of the two radiator commands; the journal row of one is read back by these names.
    public static var setHeatingName: String { "setHeating" }
    public static var setTargetTemperatureName: String { "setTargetTemperature" }

    public var actionName: String {
        switch self {
        case .turnOn:
            return "turnOn"
        case .turnOff:
            return "turnOff"
        case .setBrightness:
            return "setBrightness"
        case .setColorTemperature:
            return "setColorTemperature"
        case .setRGB:
            return "setRGB"
        case .lockDoor:
            return "lockDoor"
        case .addEntityToScene:
            return "addEntityToScene"
        case .setHeating:
            return Self.setHeatingName
        case .setValve:
            return "setValve"
        case .setTargetTemperature:
            return Self.setTargetTemperatureName
        }
    }
}

extension DeviceAction {
    /// The same command for another target.
    public func map<Other: Sendable & Codable & Equatable & Hashable>(_ transform: (Target) -> Other) -> DeviceAction<Other> {
        switch self {
        case .turnOn(let target): return .turnOn(transform(target))
        case .turnOff(let target): return .turnOff(transform(target))
        case .setBrightness(let target, let value): return .setBrightness(transform(target), value)
        case .setColorTemperature(let target, let value): return .setColorTemperature(transform(target), value)
        case .setRGB(let target, let rgb): return .setRGB(transform(target), rgb: rgb)
        case .lockDoor(let target): return .lockDoor(transform(target))
        case .addEntityToScene(let target, let sceneName, let value): return .addEntityToScene(transform(target), sceneName: sceneName, targetValue: value)
        case .setHeating(let target, let active): return .setHeating(transform(target), active: active)
        case .setValve(let target, let active): return .setValve(transform(target), active: active)
        case .setTargetTemperature(let target, let celsius): return .setTargetTemperature(transform(target), celsius: celsius)
        }
    }
}

/// A command as the server runs it: for one property.
public typealias HomeManagableAction = DeviceAction<PropertyKey>

/// A command as a configuration and an automation give it: to every function that fits the query.
public typealias DeviceCommand = DeviceAction<FunctionQuery>

public extension DeviceAction where Target == PropertyKey {
    var key: PropertyKey { target }
}

// MARK: Queries

public extension HomeManagable {
    /// The current state of a property; `nil` while it has none (`notFound`). Any other failure is logged and also gives `nil`,
    /// so a caller that can go on without the value never swallows an error unseen.
    func currentEntity(with key: PropertyKey) async -> EntityStorageItem? {
        do {
            return try await getCurrentEntity(with: key)
        } catch OptionalError.notFound {
            return nil
        } catch {
            log.warning("Failed to read the current state of a property", metadata: ["key": "\(key)", "error": "\(error)"])
            return nil
        }
    }

    /// The current states of every property that fits; a property without a known state is left out.
    func getCurrentEntities(matching query: FunctionQuery) async -> [EntityStorageItem] {
        await getCurrentEntities(with: await resolve(query))
    }

    /// When the property that fits last reported; of several, the newest report.
    func lastReport(of query: FunctionQuery) async -> Date? {
        await lastReport(ofAny: await resolve(query))
    }

    /// The changes of all properties that fit since `since`, newest first.
    func getEntityHistory(with query: FunctionQuery, since: Date) async -> [EntityStorageItem] {
        await getEntityHistory(with: await resolve(query), since: since)
    }

    /// The last `limit` changes of all properties that fit, newest first.
    func getFullEntityHistory(with query: FunctionQuery, limit: Int) async -> [EntityStorageItem] {
        await getFullEntityHistory(with: await resolve(query), limit: limit)
    }

    /// The newest write that reached a radiator that fits (the function of any property that fits).
    func lastHeatingWrite(of radiator: FunctionQuery) async -> ActionLogItem? {
        await lastHeatingWrite(ofAny: await resolve(radiator).compactMap(\.function))
    }

    /// The command queued to be sent again for a property that fits, `nil` when none waits.
    func queuedRetry(of query: FunctionQuery) async -> HomeManagableAction? {
        await queuedRetry(ofAny: await resolve(query))
    }

    /// Runs a command for every property that fits the query: each gets its own command, retry slot and journal row.
    /// A query without a hit commands nothing.
    func perform(_ command: DeviceCommand) async {
        let hits = await resolve(command.target)
        guard !hits.isEmpty else { return }
        for key in hits {
            await perform(command.map { _ in key })
        }
    }
}
