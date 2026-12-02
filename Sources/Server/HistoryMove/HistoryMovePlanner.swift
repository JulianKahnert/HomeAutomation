//
//  HistoryMovePlanner.swift
//  HomeAutomationServer
//

import Foundation
import HAModels

// The move of the stored histories: every row of `entities` gets the level it hangs on, a
// function of a device, a room or a home. The planner is pure: entities, the HomeKit inventory and the directory go in,
// the plan comes out. Nothing here reads or writes the database; `HistoryMoveStore` does.

/// One row of `entities`, with what the history behind it looks like.
struct MoveEntity: Sendable, Equatable {
    var id: UUID
    var placeId: String
    var name: String
    var characteristicsName: String?
    var characteristicType: String
    var firstChange: Date?
    var lastChange: Date?
    var changeCount: Int
}

/// One characteristic of the inventory table, reduced to what the move needs.
struct MoveInventoryRow: Sendable, Equatable {
    var homeName: String
    var roomName: String
    var accessoryName: String
    var serviceName: String
    var mappedType: String?
    var serviceIdentifier: String?
    /// The HomeKit service type, to recognise the heating service of a Matter thermostat.
    var serviceType: String?
    /// The Matter node of the accessory; `nil` for an accessory that is not paired over Matter.
    var matterNodeID: String?

    init(homeName: String,
         roomName: String,
         accessoryName: String,
         serviceName: String,
         mappedType: String?,
         serviceIdentifier: String?,
         serviceType: String? = nil,
         matterNodeID: String? = nil) {
        self.homeName = homeName
        self.roomName = roomName
        self.accessoryName = accessoryName
        self.serviceName = serviceName
        self.mappedType = mappedType
        self.serviceIdentifier = serviceIdentifier
        self.serviceType = serviceType
        self.matterNodeID = matterNodeID
    }

    /// Whether the live AdapterBridge stores `type` on the service of this row. Besides the mapped characteristic that is the
    /// valve and the offset of a Matter thermostat: HomeKit lists no characteristic for them (`mappedType` is never
    /// them), the bridge attaches them to the heating service of the accessory.
    func carries(_ type: String) -> Bool {
        if mappedType == type { return true }
        guard matterNodeID != nil, HomeKitRules.isHeatingService(serviceType) else { return false }
        return type == CharacteristicsType.valvePosition.rawValue || type == CharacteristicsType.temperatureCalibration.rawValue
    }
}

struct HistoryMoveOptions: Sendable, Equatable {
    /// The home of the server-owned values; without it the only home of the directory.
    var homeName: String?
    /// The room the fireplace stands in; without it the fireplace rows are listed as unresolved.
    var fireplaceRoom: String?

    init(homeName: String? = nil, fireplaceRoom: String? = nil) {
        self.homeName = homeName
        self.fireplaceRoom = fireplaceRoom
    }
}

/// Finds the function behind an entity key (room, accessory name, service name, characteristic type) with the inventory
/// and the directory's service addresses. The write path uses it for a key it has not seen, the move for every entity.
struct EntityFunctionMatcher: Sendable {
    enum Outcome: Sendable, Equatable {
        case none
        /// The function, and the other functions of the same device that carry the same type: when there are any, the
        /// history of the entity mixes the services.
        case unique(UUID, mixedWith: [UUID])
        /// Several devices fit: nothing is guessed.
        case ambiguous
    }

    let rows: [MoveInventoryRow]
    let functionByService: [String: UUID]
    let deviceOfFunction: [UUID: UUID]

    init(rows: [MoveInventoryRow], functionByService: [String: UUID], deviceOfFunction: [UUID: UUID]) {
        self.rows = rows
        self.functionByService = functionByService
        self.deviceOfFunction = deviceOfFunction
    }

    init(rows: [MoveInventoryRow], directory: DirectorySnapshot) {
        var byService: [String: UUID] = [:]
        let functionIDs = Set(directory.functions.map(\.id))
        for (owner, addresses) in directory.addresses where functionIDs.contains(owner) {
            for address in addresses where address.level == .service {
                byService[address.identifier] = owner
            }
        }
        self.init(rows: rows,
                  functionByService: byService,
                  deviceOfFunction: Dictionary(uniqueKeysWithValues: directory.functions.compactMap { function in function.deviceID.map { (function.id, $0) } }))
    }

    /// `room == nil` looks in every room: the second tier, the name alone.
    func match(accessory: String, characteristicsName: String?, type: String, room: String?) -> Outcome {
        var serviceNames: [UUID: String] = [:]
        for row in rows where row.accessoryName == accessory && row.carries(type) && (room == nil || row.roomName == room) {
            if let identifier = row.serviceIdentifier, let function = functionByService[identifier] {
                serviceNames[function] = row.serviceName
            }
        }
        let all = serviceNames.keys.sorted { $0.uuidString < $1.uuidString }
        guard !all.isEmpty else { return .none }
        var narrowed = characteristicsName.map { name in all.filter { serviceNames[$0] == name } } ?? all
        if narrowed.isEmpty { narrowed = all }
        let devices = Set(narrowed.compactMap { deviceOfFunction[$0] })
        guard devices.count == 1 else { return .ambiguous }
        let chosen = narrowed.sorted { (serviceNames[$0] ?? "", $0.uuidString) < (serviceNames[$1] ?? "", $1.uuidString) }[0]
        let sameDevice = all.filter { $0 != chosen && deviceOfFunction[$0] == deviceOfFunction[chosen] }
        return .unique(chosen, mixedWith: sameDevice)
    }
}

/// The level an entity hangs on after the move.
enum MoveTarget: Sendable, Equatable, Hashable {
    case function(UUID)
    case room(UUID)
    case home(UUID)
}

struct HistoryMovePlan: Sendable, Equatable {
    enum How: String, Sendable, Equatable { case direct, confirmedByName, serverOwned, orphaned }

    struct Assignment: Sendable, Equatable {
        var entity: MoveEntity
        var target: MoveTarget
        var how: How

        /// The characteristic type the row has after the move: the fireplace rows of the old schema were a switch and a
        /// deadline of the room `server`, now they are the types `fireplaceState` and `fireplaceQuestion` of a room.
        var characteristicType: String {
            guard how == .serverOwned, entity.placeId == HistoryMovePlanner.serverPlaceId, entity.name == "fireplace" else { return entity.characteristicType }
            return entity.characteristicType == "switcher" ? "fireplaceState" : "fireplaceQuestion"
        }
    }

    /// A match by the accessory name alone: Julian confirms it once.
    struct Proposal: Sendable, Equatable {
        var entity: MoveEntity
        var functionID: UUID
        var deviceName: String
        var functionName: String
        var deviceRoom: String?
    }

    /// An entity that no assignment took: it stays as it is until Julian decides.
    struct Orphan: Sendable, Equatable {
        var entity: MoveEntity
        var reason: String
    }

    /// The history of a service that has no device in HomeKit any more: it hangs on a function without a device, so the
    /// values stay readable and no entity is left without a level.
    struct OrphanedFunction: Sendable, Equatable {
        var function: DirectoryFunction
        var entities: [MoveEntity]
    }

    /// A history that holds several services of one device in one row (the Rainbird zones).
    struct Mixed: Sendable, Equatable {
        var entity: MoveEntity
        var assignedFunctionID: UUID
        var deviceName: String
        var functionNames: [String]
    }

    var assignments: [Assignment] = []
    var proposals: [Proposal] = []
    var orphans: [Orphan] = []
    var orphanedFunctions: [OrphanedFunction] = []
    var mixed: [Mixed] = []
    var placements = PlacementWork()
    /// A confirmation that no longer matches a proposal (the entity or the function is gone or another one).
    var rejectedConfirmations: [UUID] = []
}

/// Corrections of the placements that belong to the move. A placement is only made earlier or inserted as an ended one.
struct PlacementWork: Sendable, Equatable {
    /// Placement id to its new, earlier beginning.
    var startMoves: [UUID: Date] = [:]
    var inserts: [DirectoryPlacement] = []
    var notes: [String] = []
}

enum HistoryMovePlanner {
    /// The name of the room `server`, where the old schema kept the server-owned values.
    static let serverPlaceId = "server"

    /// - Parameter confirmed: entity id to the function id of a proposal that Julian confirmed.
    static func plan(entities: [MoveEntity],
                     inventory: [MoveInventoryRow],
                     directory: DirectorySnapshot,
                     options: HistoryMoveOptions = HistoryMoveOptions(),
                     confirmed: [UUID: UUID] = [:]) -> HistoryMovePlan {
        let matcher = EntityFunctionMatcher(rows: inventory, directory: directory)
        let functions = Dictionary(uniqueKeysWithValues: directory.functions.map { ($0.id, $0) })
        let devices = Dictionary(uniqueKeysWithValues: directory.devices.map { ($0.id, $0) })
        var plan = HistoryMovePlan()

        func names(_ function: UUID) -> (device: String, function: String) {
            let record = functions[function]
            return (record?.deviceID.flatMap { devices[$0]?.name } ?? "?", record?.name ?? "?")
        }

        var orphaned: [MoveEntity] = []
        for entity in entities.sorted(by: { ($0.placeId, $0.name, $0.characteristicType) < ($1.placeId, $1.name, $1.characteristicType) }) {
            if entity.placeId == serverPlaceId {
                switch serverOwnedTarget(of: entity, matcher: matcher, directory: directory, options: options) {
                case .success(let target):
                    plan.assignments.append(.init(entity: entity, target: target, how: .serverOwned))
                case .failure(let reason):
                    plan.orphans.append(.init(entity: entity, reason: reason.text))
                }
                continue
            }
            switch matcher.match(accessory: entity.name, characteristicsName: entity.characteristicsName, type: entity.characteristicType, room: entity.placeId) {
            case .unique(let function, let others):
                plan.assignments.append(.init(entity: entity, target: .function(function), how: .direct))
                if !others.isEmpty {
                    plan.mixed.append(.init(entity: entity,
                                            assignedFunctionID: function,
                                            deviceName: names(function).device,
                                            functionNames: ([function] + others).map { names($0).function }.sorted()))
                }
            case .ambiguous:
                plan.orphans.append(.init(entity: entity, reason: "Mehrere Geräte im Raum \(entity.placeId) passen"))
            case .none:
                switch matcher.match(accessory: entity.name, characteristicsName: entity.characteristicsName, type: entity.characteristicType, room: nil) {
                case .unique(let function, _):
                    let label = names(function)
                    if confirmed[entity.id] == function {
                        plan.assignments.append(.init(entity: entity, target: .function(function), how: .confirmedByName))
                    } else {
                        plan.proposals.append(.init(entity: entity,
                                                    functionID: function,
                                                    deviceName: label.device,
                                                    functionName: label.function,
                                                    deviceRoom: currentRoom(ofDevice: functions[function].flatMap(\.deviceID), directory: directory)))
                    }
                case .ambiguous:
                    plan.orphans.append(.init(entity: entity, reason: "Der Name \(entity.name) passt zu mehreren Geräten"))
                case .none:
                    orphaned.append(entity)
                }
            }
        }
        // One function without a device per service (room, accessory and service name), whatever its types.
        let services = Dictionary(grouping: orphaned) { "\($0.placeId)\u{1F}\($0.name)\u{1F}\($0.characteristicsName ?? "")" }
        for key in services.keys.sorted() {
            guard let group = services[key], let first = group.first else { continue }
            let function = DirectoryFunction(id: UUID(),
                                             deviceID: nil,
                                             kind: .other,
                                             name: first.characteristicsName ?? first.name,
                                             lastSeen: group.compactMap(\.lastChange).max() ?? Date())
            plan.orphanedFunctions.append(.init(function: function, entities: group))
            for entity in group {
                plan.assignments.append(.init(entity: entity, target: .function(function.id), how: .orphaned))
            }
        }
        let applied = Set(plan.assignments.filter { $0.how == .confirmedByName }.map(\.entity.id))
        let dropped = dropConflicts(in: &plan)
        plan.rejectedConfirmations = confirmed.keys.filter { !applied.contains($0) }.sorted { $0.uuidString < $1.uuidString }
        plan.placements = placementWork(for: plan.assignments + dropped, directory: directory)
        return plan
    }

    /// A property exists once per level and type (the unique key of `entities`). When several rows of the old schema land on
    /// the same one (a device renamed in HomeKit left a row under each name), the row with the newest value gets it and
    /// the others stay without a level, listed under "ohne Entscheidung": Julian merges them by hand before the schema
    /// changes (migration plan), nothing is merged or deleted here.
    /// - Returns: the dropped assignments. The history stays under its old name, but the device stood in that room, so the
    ///   placements are made for them as well.
    private static func dropConflicts(in plan: inout HistoryMovePlan) -> [HistoryMovePlan.Assignment] {
        var dropped: [HistoryMovePlan.Assignment] = []
        struct Slot: Hashable { var target: MoveTarget; var type: String }
        var winners: [Slot: HistoryMovePlan.Assignment] = [:]
        for assignment in plan.assignments {
            let slot = Slot(target: assignment.target, type: assignment.characteristicType)
            if let current = winners[slot], (current.entity.lastChange ?? .distantPast) >= (assignment.entity.lastChange ?? .distantPast) { continue }
            winners[slot] = assignment
        }
        var kept: [HistoryMovePlan.Assignment] = []
        for assignment in plan.assignments {
            let slot = Slot(target: assignment.target, type: assignment.characteristicType)
            if let winner = winners[slot], winner.entity.id != assignment.entity.id {
                plan.orphans.append(.init(entity: assignment.entity, reason: "Dieselbe Eigenschaft hat schon der Verlauf \(winner.entity.placeId) / \(winner.entity.name): zusammenführen"))
                dropped.append(assignment)
            } else {
                kept.append(assignment)
            }
        }
        plan.assignments = kept
        return dropped
    }

    // MARK: Server-owned values

    private struct Unresolved: Error { var text: String }

    private static func serverOwnedTarget(of entity: MoveEntity,
                                          matcher: EntityFunctionMatcher,
                                          directory: DirectorySnapshot,
                                          options: HistoryMoveOptions) -> Result<MoveTarget, Unresolved> {
        func home() -> Result<DirectoryHome, Unresolved> {
            if let name = options.homeName {
                guard let home = directory.homes.first(where: { $0.name == name }) else { return .failure(Unresolved(text: "Zuhause \(name) fehlt im Verzeichnis")) }
                return .success(home)
            }
            guard directory.homes.count == 1, let only = directory.homes.first else {
                return .failure(Unresolved(text: directory.homes.isEmpty ? "Kein Zuhause im Verzeichnis" : "Mehrere Zuhause: --home angeben"))
            }
            return .success(only)
        }
        func room(named name: String) -> Result<MoveTarget, Unresolved> {
            switch home() {
            case .failure(let error):
                return .failure(error)
            case .success(let home):
                guard let room = directory.rooms.first(where: { $0.homeID == home.id && $0.name == name }) else {
                    return .failure(Unresolved(text: "Raum \(name) fehlt im Verzeichnis"))
                }
                return .success(.room(room.id))
            }
        }
        switch (entity.name, entity.characteristicType) {
        case ("outdoor", "temperatureSensor"), ("electricityPrice", "energyPrice"):
            return home().map { .home($0.id) }
        case ("fireplace", "switcher"), ("fireplace", "deadline"):
            guard let name = options.fireplaceRoom else { return .failure(Unresolved(text: "Kamin: Raum mit --fireplace-room angeben")) }
            return room(named: name)
        case (_, "deadline"):
            // "<room>/<accessory>": the room or the accessory may hold a slash itself, so every split is tried.
            let characters = Array(entity.name)
            for index in characters.indices where characters[index] == "/" {
                let roomName = String(characters[..<index]), accessory = String(characters[characters.index(after: index)...])
                if case .unique(let function, _) = matcher.match(accessory: accessory, characteristicsName: nil, type: "contactSensor", room: roomName) {
                    return .success(.function(function))
                }
            }
            return .failure(Unresolved(text: "Kein Kontakt zu dieser Fensterfrist im Bestand"))
        case (_, "targetTemperature"):
            return room(named: entity.name)
        default:
            return .failure(Unresolved(text: "Unbekannter servereigener Wert"))
        }
    }

    // MARK: Placements

    private static func currentRoom(ofDevice device: UUID?, directory: DirectorySnapshot) -> String? {
        guard let device, let placement = directory.placements.first(where: { $0.deviceID == device && $0.until == nil }) else { return nil }
        return directory.rooms.first { $0.id == placement.roomID }?.name
    }

    /// The first placement of a device begins with its first measurement, and a history under another room than today's
    /// becomes an ended placement in that room. Only for a device with exactly one placement.
    static func placementWork(for assignments: [HistoryMovePlan.Assignment], directory: DirectorySnapshot) -> PlacementWork {
        var work = PlacementWork()
        var byDevice: [UUID: [MoveEntity]] = [:]
        let deviceOfFunction = Dictionary(uniqueKeysWithValues: directory.functions.compactMap { function in function.deviceID.map { (function.id, $0) } })
        for assignment in assignments {
            if case .function(let function) = assignment.target, assignment.how != .serverOwned, let device = deviceOfFunction[function] {
                byDevice[device, default: []].append(assignment.entity)
            }
        }
        let deviceNames = Dictionary(uniqueKeysWithValues: directory.devices.map { ($0.id, $0.name) })
        for (device, entities) in byDevice.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            let label = deviceNames[device] ?? device.uuidString
            let placements = directory.placements.filter { $0.deviceID == device }
            guard placements.count == 1, let placement = placements.first, let homeID = directory.devices.first(where: { $0.id == device })?.homeID else {
                work.notes.append("\(label): Aufstellungen nicht angepasst (\(placements.count) vorhanden, erwartet eine)")
                continue
            }
            let currentRoom = directory.rooms.first { $0.id == placement.roomID }
            var spans: [String: (first: Date, last: Date)] = [:]
            for entity in entities {
                guard let first = entity.firstChange, let last = entity.lastChange else { continue }
                let span = spans[entity.placeId]
                spans[entity.placeId] = (min(span?.first ?? first, first), max(span?.last ?? last, last))
            }
            var start = placement.from
            var older: [(room: UUID, from: Date, until: Date)] = []
            for (roomName, span) in spans.sorted(by: { $0.value.first < $1.value.first }) {
                if roomName == currentRoom?.name {
                    start = min(start, span.first)
                } else if let room = directory.rooms.first(where: { $0.homeID == homeID && $0.name == roomName }) {
                    older.append((room.id, span.first, span.last))
                } else {
                    work.notes.append("\(label): Raum \(roomName) fehlt im Verzeichnis, keine Aufstellung dort")
                }
            }
            // The device stood in the older room until its last value there, and the current room begins no later.
            if spans[currentRoom?.name ?? ""] == nil, let lastEnd = older.map(\.until).max() {
                start = min(start, lastEnd)
            }
            for entry in older {
                let until = min(entry.until, start)
                if until > entry.from {
                    work.inserts.append(DirectoryPlacement(id: UUID(), deviceID: device, roomID: entry.room, from: entry.from, until: until))
                }
            }
            if start < placement.from { work.startMoves[placement.id] = start }
        }
        return work
    }
}
