//
//  HomeManagable.swift
//  
//
//  Created by Julian Kahnert on 03.07.24.
//

import Foundation

@globalActor
public actor HomeManagerActor: GlobalActor {
    public static let shared = HomeManagerActor()
}

@HomeManagerActor
public protocol HomeManagable: Sendable {
    func getCurrentEntity(with entityId: EntityId) async throws -> EntityStorageItem
    /// When each reporting source (an origin: `homekit`, `server` or a job name) last reported, a replay included.
    /// Memory only, so a source is missing after a restart until its first report.
    func lastReports() async -> [String: Date]
    /// When the entity last reported, a replay included; `nil` while unknown (after a restart until its first report).
    func lastReport(of entityId: EntityId) async -> Date?
    /// The changes of the entity the server holds in memory since `since` (the last 3 hours), newest first; a decision
    /// reads this, never the database. A longer history is ``getFullEntityHistory(with:limit:)``.
    func getEntityHistory(with entityId: EntityId, since: Date) async -> [EntityStorageItem]
    /// The last `limit` changes of the entity, newest first: the database's, joined with the memory's that may not be
    /// stored yet. Reads the database, so only a run that may wait for it (not `shouldTrigger`) calls it.
    func getFullEntityHistory(with entityId: EntityId, limit: Int) async -> [EntityStorageItem]
    /// When a notification with this id was last sent by this server process; `nil` if none was since the start.
    func lastNotificationDate(id: String) async -> Date?
    /// The newest write that reached `radiator` (matched by room and name, whatever the characteristic),
    /// `nil` when there is none or the server does not record them.
    func lastHeatingWrite(of radiator: EntityId) async -> ActionLogItem?
    /// The command queued to be sent again for `entityId` after it failed, `nil` when none waits.
    func queuedRetry(of entityId: EntityId) async -> HomeManagableAction?
    func getAllEntitiesLive() async throws -> [EntityStorageItem]
    /// Asks the adapter which entities HomeKit knows, without reading a value; throws while the adapter is not connected.
    func knownEntityIds() async throws -> Set<EntityId>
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
    ///   - entityId: A server-owned entity: `entityId.isServerOwned`.
    ///   - value: Must fit the shape of the entity's value kind.
    ///   - origin: `server` (default), `app` or the name of a polling job (`Origin.job(_:)`).
    ///   - ifCurrent: A precondition on the entity's current state (`nil` while unknown). It is checked in the same
    ///     synchronous section that sets the state, so no other writer can change the entity between the check and
    ///     the write; read, decide and report in two calls and one can. When it returns `false` nothing is reported.
    /// - Returns: The state after the report, read in the same synchronous section that set it, with whether it
    ///   changed; `nil` when `ifCurrent` refused the report. The ``report(_:value:origin:ifCurrent:)`` extension
    ///   reduces it to the `changed` flag.
    /// - Throws: ``ReportError`` for a report that is refused: an entity that is not server-owned, a value that does
    ///   not fit the kind. That is a programmer error of the caller, not an outcome.
    func reportState(_ entityId: EntityId, value: Value, origin: Origin, ifCurrent: @Sendable (EntityStorageItem?) -> Bool) async throws -> StateChange?
    /// The current states of all entities of one characteristic type, in no particular order; from memory.
    func states(of type: CharacteristicsType) async -> [EntityStorageItem]

    func perform(_ action: HomeManagableAction) async
    func trigger(scene sceneName: String) async
    func getLocation() async -> Location
    /// Hands a push or Live Activity update over to the notification adapter. Deliveries leave in the order
    /// they were handed over, also when one send is slow; a failed send is logged, not thrown.
    func deliver(_ delivery: Delivery) async
    /// Whether HomeKit works end to end; shared by `/health` and the `HealthCheck` automation.
    func homeKitHealth() async -> HomeKitHealth
    /// Runs one step of the database upkeep (cleanup, rollup). A no-op where the host has no database upkeep.
    func performStorageUpkeep(_ step: StorageUpkeepStep, now: Date) async throws
}

/// Why a report was refused.
public enum ReportError: Error, Equatable {
    case notServerOwned(EntityId)
    case valueDoesNotFit(EntityId)
}

public extension HomeManagable {
    /// Like ``reportState(_:value:origin:ifCurrent:)``, reduced to whether the state changed (`false` for a replay or a
    /// refusal by `ifCurrent`).
    @discardableResult
    func report(_ entityId: EntityId, value: Value, origin: Origin, ifCurrent: @Sendable (EntityStorageItem?) -> Bool) async throws -> Bool {
        try await reportState(entityId, value: value, origin: origin, ifCurrent: ifCurrent)?.changed ?? false
    }

    /// Reports unconditionally, with origin `server` unless given.
    @discardableResult
    func report(_ entityId: EntityId, value: Value, origin: Origin = .server) async throws -> Bool {
        try await report(entityId, value: value, origin: origin, ifCurrent: { _ in true })
    }
}

public enum HomeManagableAction: CustomStringConvertible, Sendable, Codable, Equatable {
    public enum SceneEntityAction: Sendable, Codable, Equatable {
        case lockDoor
        // swiftlint:disable:next identifier_name - "on" is the Codable key in stored config JSON and used by the config repo
        case on
        case off
    }
    case turnOn(EntityId)
    case turnOff(EntityId)
    case setBrightness(EntityId, Float)
    case setColorTemperature(EntityId, Float)
    case setRGB(EntityId, rgb: RGB)
    case lockDoor(EntityId)
    case addEntityToScene(EntityId, sceneName: String, targetValue: SceneEntityAction)
    case setHeating(EntityId, active: Bool)
    case setValve(EntityId, active: Bool)
    /// Writes the heating threshold of a radiator (`.targetTemperature`); rounded to 0.5 °C, the step of the Eve Thermo.
    case setTargetTemperature(EntityId, celsius: Double)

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

    public var entityId: EntityId {
        switch self {
        case .turnOn(let entityId):
            return entityId
        case .turnOff(let entityId):
            return entityId
        case .setBrightness(let entityId, _):
            return entityId
        case .setColorTemperature(let entityId, _):
            return entityId
        case .setRGB(let entityId, _):
            return entityId
        case .lockDoor(let entityId):
            return entityId
        case .addEntityToScene(let entityId, _, _):
            return entityId
        case .setHeating(let entityId, _):
            return entityId
        case .setValve(let entityId, _):
            return entityId
        case .setTargetTemperature(let entityId, _):
            return entityId
        }
    }

    /// The `actionName` of the two radiator commands; the journal row of one is read back by these names.
    public static let setHeatingName = "setHeating"
    public static let setTargetTemperatureName = "setTargetTemperature"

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
