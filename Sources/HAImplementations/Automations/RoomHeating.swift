//
//  RoomHeating.swift
//  HAImplementations
//

import Foundation
import HAModels

/// Heats one room (glossary: room) after its plan. It is the only writer of the room's radiators.
///
/// It writes the plan target at each switch point and once after a configuration deploy. A plain server
/// start re-applies only the overrides (an open window, the fireplace on) and writes no plan target, so a
/// manual change at a radiator stays until the next switch point.
public struct RoomHeating: Automatable {
    public var isActive = true
    public let name: String
    public let home: HomeName
    /// The heating room (glossary: Heizraum): a room of `home`.
    public let room: RoomName
    public let radiators: [Radiator]
    /// Contacts that switch the room off while open (glossary: contact): the window contacts of the room and
    /// the fireplace when the room follows it (all radiators, or only those the contact lists).
    public let contacts: [RoomContact]
    /// `nil` for a room without a plan of its own: it follows the standard plan.
    public let plan: HeatingPlan?
    public let configuration: HeatingConfiguration
    /// The room's own temperature sensor; `nil` when the actual value is the mean of the radiators alone; with it, the mean of the room sensors and the radiators together. Display only.
    public let roomSensor: FunctionQuery?
    /// The name of the room in the Heizung tab; `nil` shows the room.
    public let displayName: String?
    /// The label under the room's bar in the overview; `nil` derives it from the name.
    public let shortLabel: String?

    /// The plan this room follows.
    public var effectivePlan: HeatingPlan { plan ?? configuration.standardPlan }

    public init(_ name: String, home: HomeName, room: RoomName, radiators: [Radiator], contacts: [RoomContact] = [], plan: HeatingPlan? = nil, roomSensor: FunctionQuery? = nil, displayName: String? = nil, shortLabel: String? = nil, configuration: HeatingConfiguration) {
        self.displayName = displayName
        self.shortLabel = shortLabel
        self.roomSensor = roomSensor
        self.name = name
        self.home = home
        self.room = room
        self.radiators = radiators
        self.contacts = contacts
        self.plan = plan
        self.configuration = configuration
    }

    /// What the room endpoint needs to build the detail of this room: the queries resolved to the properties that
    /// answer them now. Every device that fits counts: each radiator that has a thermometer and a valve is one, each
    /// contact that fits is one. A radiator without a thermometer is left out.
    /// - Parameters:
    ///   - roomID: The identity of the heating room (the directory's).
    ///   - directory: The directory the queries are resolved in.
    ///   - timeZone: The time zone of the home the room stands in.
    public func heatingSources(roomID: RoomID, directory: any FunctionDirectory, timeZone: TimeZone = HeatingRoomSources.defaultTimeZone) async -> HeatingRoomSources {
        var sourceRadiators: [HeatingRoomSources.Radiator] = []
        for radiator in radiators {
            let valves = await directory.entries(matching: radiator.valvePositionQuery)
            let targets = await directory.entries(matching: radiator.targetTemperatureQuery)
            let heatings = await directory.entries(matching: radiator.heatingQuery)
            for temperature in await directory.entries(matching: radiator.temperatureQuery) {
                // The valve and the target belong to the device of the thermometer: same room and device name.
                guard let valve = valves.first(where: { $0.place.device == temperature.place.device }) else { continue }
                let target = targets.first { $0.place.device == temperature.place.device }
                let functions = ([temperature, valve] + [target].compactMap { $0 } + heatings.filter { $0.place.device == temperature.place.device })
                    .compactMap(\.key.function)
                sourceRadiators.append(.init(name: temperature.place.deviceLabel ?? "",
                                             temperatureKey: temperature.key,
                                             valvePositionKey: valve.key,
                                             targetTemperatureKey: target?.key,
                                             functions: Set(functions)))
            }
        }
        var sourceContacts: [HeatingRoomSources.Contact] = []
        for contact in contacts {
            switch contact {
            case .window(let sensor):
                for entry in await directory.entries(matching: sensor.contactSensorQuery) {
                    sourceContacts.append(.init(source: .window, name: entry.place.deviceLabel ?? "", key: entry.key))
                }
            case .fireplace(let fireplace, _):
                for key in await directory.keys(matching: fireplace.stateQuery) {
                    sourceContacts.append(.init(source: .fireplace, name: "Kamin", key: key))
                }
            }
        }
        var sensors: [HeatingRoomSources.RoomSensor] = []
        if let roomSensor {
            for entry in await directory.entries(matching: roomSensor) {
                sensors.append(.init(name: entry.place.deviceLabel ?? room.name, key: entry.key))
            }
        }
        var sources = HeatingRoomSources(roomID: roomID,
                                         name: displayName ?? room.name,
                                         radiators: sourceRadiators,
                                         roomSensors: sensors,
                                         timeZone: timeZone,
                                         plan: effectivePlan,
                                         followsFireplace: contacts.contains { $0.source == .fireplace },
                                         contacts: sourceContacts)
        sources.shortName = shortLabel
        return sources
    }

    public func shouldTrigger(with event: HomeEvent, using homeManager: HomeManagable) async throws -> Bool {
        switch event {
        case .time(let date):
            return effectivePlan.switchPoint(at: date) != nil
        case .configDeployed:
            return true
        case .change(let reading):
            guard let contact = firstContact(reporting: reading) else { return false }
            // An opening starts the delay. A closing matters only when it ends a state the server acted on:
            // the re-sent closed contacts after a restart must not write the plan over a
            // manual change.
            if contact.isOpen(reading.item) { return true }
            return await endedOffState(of: contact, using: homeManager)
        case .serverStarted:
            // Re-apply the overrides from the stored contact states, without waiting for the adapter to
            // re-send them. All closed: nothing to do, the radiators keep their manual values.
            return await !offStates(using: homeManager).isEmpty
        case .sunrise, .sunset:
            return false
        }
    }

    private func firstContact(reporting reading: Reading) -> RoomContact? {
        contacts.first { $0.isReported(by: reading) }
    }

    public func execute(using homeManager: HomeManagable) async throws {
        // A time event counts at its own minute, also when it is processed late (a backlog of events).
        var now = Date()
        if case .time(let date) = AutomationRunContext.event {
            now = date
        }
        try await execute(using: homeManager, now: now)
    }

    /// Recomputes the room from `now` and the contacts, so a trigger that supersedes a running run (even
    /// one sleeping in the window delay) needs nothing from it. Every radiator follows the contacts that
    /// affect it (glossary: contact); the others follow the plan.
    ///
    /// - A radiator with a contact open for the delay: off, reason of that contact. A contact open for less
    ///   waits the rest of the delay and looks again; a run cancelled meanwhile writes nothing.
    /// - A radiator without: the plan target at a switch point (reason `plan`), when the contact that took
    ///   it off just closed (reason of the contact: back to the plan at once, not to an old manual value),
    ///   and `system` after a deploy (`isDeploy`), also while other radiators of the room are off. A switch
    ///   point reports the room's plan target as a server-owned entity first (also while every radiator is off),
    ///   so the plan line of the Heizung tab follows the plan. A radiator that no switch point, no closing and no deploy concerns keeps its value.
    func execute(using homeManager: HomeManagable,
                 now: Date,
                 isDeploy: Bool = AutomationRunContext.isConfigDeploy,
                 sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async throws {
        let isSwitchPoint = effectivePlan.switchPoint(at: now) != nil
        if let target = effectivePlan.planTarget(at: now) {
            // an unchanged target is no change: the history keeps only the switch points that moved it
            if let key = await homeManager.planTargetKey(home: home, room: room) {
                try await homeManager.report(key, value: .number(target))
            } else {
                log.warning("The heating room is not in the directory, its plan target is not reported", metadata: ["room": "\(room)"])
            }
        }
        let off = try await switchOff(from: now, sleep: sleep, using: homeManager)
        // A radiator whose contact closed within its delay never went off: it follows the plan like the others.
        await writePlan(to: radiators.filter { !off.contains($0.heatingQuery) }, now: now, isSwitchPoint: isSwitchPoint, isDeploy: isDeploy, using: homeManager)
    }

    /// Switches off every radiator whose contact has been open for its delay, waiting out the delays still
    /// running. Returns the `heatingQuery`s it switched off.
    private func switchOff(from now: Date, sleep: @Sendable (Duration) async throws -> Void, using homeManager: HomeManagable) async throws -> Set<FunctionQuery> {
        var current = now
        var written: Set<FunctionQuery> = []
        while true {
            // the contacts may have changed while waiting: look again
            let offs = await offStates(using: homeManager).filter { !written.contains($0.radiator.heatingQuery) }
            for off in offs where off.at <= current {
                written.insert(off.radiator.heatingQuery)
                await HeatingWriteContext.withReason(off.contact.reason) {
                    await off.radiator.turnOff(with: homeManager)
                }
            }
            guard let next = offs.map(\.at).filter({ $0 > current }).min() else { return written }
            try await sleep(.seconds(next.timeIntervalSince(current)))
            current = next
        }
    }

    /// Writes the plan target to the `targets` that a switch point or a closing contact concerns. With
    /// `isDeploy` every other radiator gets it too, with reason `system`.
    private func writePlan(to targets: [Radiator], now: Date, isSwitchPoint: Bool, isDeploy: Bool, using homeManager: HomeManagable) async {
        guard let target = effectivePlan.planTarget(at: now) else {
            log.warning("Room has no plan target", metadata: ["room": "\(room)", "date": "\(now)"])
            return
        }
        // A switch point writes every target with reason plan, whichever contact just closed.
        var ended: [FunctionQuery: RoomContact] = [:]
        for radiator in targets where !isSwitchPoint {
            if let contact = await contactJustEndedOffState(of: radiator, now: now, using: homeManager) {
                ended[radiator.heatingQuery] = contact
            }
        }
        // A closing concerns only the radiators it ended; only without one is this a deploy.
        let isSystemWrite = isDeploy && ended.isEmpty
        for radiator in targets {
            let reason: HeatingWriteReason
            if isSwitchPoint {
                reason = .plan
            } else if let contact = ended[radiator.heatingQuery] {
                reason = contact.reason
            } else if isSystemWrite {
                reason = .system
            } else {
                continue
            }
            await HeatingWriteContext.withReason(reason) {
                await radiator.setTarget(target, with: homeManager)
            }
        }
    }

    /// The radiators that a contact switches off, with the open contact that takes each off first and when:
    /// its open time plus its own delay (window delay for a window, none for the fireplace). A radiator
    /// without an open contact is not listed; an unreachable contact counts as closed.
    private func offStates(using homeManager: HomeManagable) async -> [(radiator: Radiator, contact: RoomContact, at: Date)] {
        var open: [(contact: RoomContact, at: Date)] = []
        for contact in contacts {
            guard let state = await contact.currentState(with: homeManager), state.isOpen else { continue }
            open.append((contact, state.since.addingTimeInterval(contact.delay(in: configuration))))
        }
        return radiators.compactMap { radiator in
            open.filter { $0.contact.affects(radiator) }.min { $0.at < $1.at }.map { (radiator, $0.contact, $0.at) }
        }
    }

    /// Whether the server switched a radiator that `contact` affects off and has not written it since. It reads
    /// what the server wrote, not the history of the contact: a closed contact the adapter re-sends says nothing
    /// about what the room did.
    private func endedOffState(of contact: RoomContact, using homeManager: HomeManagable) async -> Bool {
        for radiator in radiators where contact.affects(radiator) {
            if await isSwitchedOff(radiator, using: homeManager) { return true }
        }
        return false
    }

    /// Whether the last write that reached `radiator` switched it off, or an off that failed waits to be sent
    /// again. Whichever contact's reason it carries: a duplicate off is not recorded, so after a handover between
    /// two contacts the reason can be the earlier one. The queued off counts so a contact that closes before the
    /// retry went through writes the plan, whose command replaces the retry.
    private func isSwitchedOff(_ radiator: Radiator, using homeManager: HomeManagable) async -> Bool {
        if case .setHeating(_, active: false) = await homeManager.queuedRetry(of: radiator.heatingQuery) { return true }
        // The newest write of the radiator, whatever its characteristic: of the heating or of the target temperature.
        let writes = [await homeManager.lastHeatingWrite(of: radiator.heatingQuery), await homeManager.lastHeatingWrite(of: radiator.targetTemperatureQuery)]
        return writes.compactMap { $0 }.max { $0.timestamp < $1.timestamp }?.isActive == false
    }

    /// The contact that closed within the last minute, ending a state the server switched `radiator` off for.
    private func contactJustEndedOffState(of radiator: Radiator, now: Date, using homeManager: HomeManagable) async -> RoomContact? {
        for contact in contacts where contact.affects(radiator) {
            guard let current = await contact.currentState(with: homeManager), !current.isOpen, now.timeIntervalSince(current.since) < 60 else { continue }
            if await isSwitchedOff(radiator, using: homeManager) { return contact }
        }
        return nil
    }
}
