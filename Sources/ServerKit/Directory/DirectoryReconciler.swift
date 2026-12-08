//
//  DirectoryReconciler.swift
//  HomeAutomationServer
//

import Foundation
import HAHomeKitModels
import HAModels

/// Brings the directory up to date with one HomeKit inventory (ADR-010, ADR-011), without any question to anyone:
/// what it cannot assign with certainty becomes a new device, and a moved device ends its placement and begins a new one.
///
/// The ranking of the features, strongest first:
/// 1. serial number together with manufacturer and model,
/// 2. the Matter node id,
/// 3. room, name and model.
/// A stored and an observed device are compared on the strongest feature both have; they are the same device when
/// that feature is equal. Only exactly one such stored device is taken. Among several, the current HomeKit address
/// of the accessory breaks the tie (steady state of identical twins); without exactly one the device is new.
struct DirectoryReconciler {
    private var state: DirectorySnapshot
    private let now: Date
    private var claimedHomes = Set<UUID>()
    private var claimedDevices = Set<UUID>()

    private init(state: DirectorySnapshot, now: Date) {
        self.state = state
        self.now = now
    }

    /// The directory after the inventory; the caller diffs it against `snapshot` with `changes(since:)`.
    static func reconcile(_ inventory: HomeKitInventory, into snapshot: DirectorySnapshot, at now: Date) -> DirectorySnapshot {
        var reconciler = Self(state: snapshot, now: now)
        for home in inventory.homes {
            reconciler.reconcile(home)
        }
        return reconciler.state
    }

    // MARK: Homes, rooms, zones

    private mutating func reconcile(_ home: HomeKitInventory.Home) {
        let homeID = resolveHome(named: home.name)
        var roomByName: [String: UUID] = [:]
        var roomByIdentifier: [String: UUID] = [:]
        for room in home.rooms {
            let id = resolveRoom(named: room.name, in: homeID)
            roomByName[room.name] = id
            if let identifier = room.uniqueIdentifier { roomByIdentifier[identifier] = id }
        }
        for zone in home.zones {
            resolveZone(zone, in: homeID, roomByIdentifier: roomByIdentifier)
        }
        for group in observedDevices(of: home) {
            reconcile(group, in: homeID, roomID: roomByName[group.roomName])
        }
    }

    private mutating func resolveHome(named name: String) -> UUID {
        let candidates = state.homes.filter { $0.name == name && !claimedHomes.contains($0.id) }
        let id = candidates.count == 1 ? candidates[0].id : UUID()
        claimedHomes.insert(id)
        if !state.homes.contains(where: { $0.id == id }) {
            state.homes.append(DirectoryHome(id: id, name: name))
        }
        return id
    }

    private mutating func resolveRoom(named name: String, in homeID: UUID) -> UUID {
        if let room = state.rooms.first(where: { $0.homeID == homeID && $0.name == name }) {
            return room.id
        }
        let room = DirectoryRoom(id: UUID(), homeID: homeID, name: name)
        state.rooms.append(room)
        return room.id
    }

    private mutating func resolveZone(_ zone: HomeKitInventory.Zone, in homeID: UUID, roomByIdentifier: [String: UUID]) {
        let roomIDs = Set(zone.roomIdentifiers.compactMap { roomByIdentifier[$0] }).sorted { $0.uuidString < $1.uuidString }
        if let index = state.zones.firstIndex(where: { $0.homeID == homeID && $0.name == zone.name }) {
            state.zones[index].roomIDs = roomIDs
        } else {
            state.zones.append(DirectoryZone(id: UUID(), homeID: homeID, name: zone.name, roomIDs: roomIDs))
        }
    }

    // MARK: Observed devices

    /// One piece of hardware as the inventory shows it: one accessory, or all accessories with the same serial number,
    /// manufacturer and model.
    private struct ObservedDevice {
        var accessories: [HomeKitInventory.Accessory]
        var roomName: String
        var home: String

        var first: HomeKitInventory.Accessory { accessories[0] }
        var serialNumber: String? { first.serialNumber }
        var matterNodeID: String? { accessories.lazy.compactMap(\.matterNodeID).first }

        var features: [String: String] {
            var features = [FeatureName.name: first.name, FeatureName.roomName: roomName]
            features[FeatureName.serialNumber] = serialNumber
            features[FeatureName.manufacturer] = first.manufacturer
            features[FeatureName.model] = first.model
            features[FeatureName.matterNodeID] = matterNodeID
            return features
        }
    }

    private func observedDevices(of home: HomeKitInventory.Home) -> [ObservedDevice] {
        var groups: [ObservedDevice] = []
        var indexBySerial: [String: Int] = [:]
        for room in home.rooms {
            for accessory in room.accessories {
                if let serial = accessory.serialNumber {
                    let key = [serial, accessory.manufacturer ?? "", accessory.model ?? ""].joined(separator: "\u{1F}")
                    if let index = indexBySerial[key] {
                        groups[index].accessories.append(accessory)
                        continue
                    }
                    indexBySerial[key] = groups.count
                }
                groups.append(ObservedDevice(accessories: [accessory], roomName: room.name, home: home.name))
            }
        }
        // The first accessory of a group names the device and gives its room; sorted by name so the order of HomeKit does not matter.
        return groups.map { group in
            var group = group
            if group.accessories.count > 1 {
                let roomOfName = Dictionary(home.rooms.flatMap { room in room.accessories.map { ($0.name, room.name) } }) { first, _ in first }
                group.accessories.sort { $0.name < $1.name }
                group.roomName = roomOfName[group.accessories[0].name] ?? group.roomName
            }
            return group
        }
    }

    // MARK: Recognition

    /// Whether a stored and an observed device are the same, by the strongest feature both have.
    static func isSameDevice(observed: [String: String], stored: [String: String]) -> Bool {
        if let observedSerial = observed[FeatureName.serialNumber], let storedSerial = stored[FeatureName.serialNumber] {
            return observedSerial == storedSerial
                && observed[FeatureName.manufacturer] == stored[FeatureName.manufacturer]
                && observed[FeatureName.model] == stored[FeatureName.model]
        }
        if let observedNode = observed[FeatureName.matterNodeID], let storedNode = stored[FeatureName.matterNodeID] {
            return observedNode == storedNode
        }
        return observed[FeatureName.roomName] == stored[FeatureName.roomName]
            && observed[FeatureName.name] == stored[FeatureName.name]
            && observed[FeatureName.model] == stored[FeatureName.model]
    }

    private func pick<T>(_ candidates: [T], tieBreak: (T) -> Bool) -> T? {
        if candidates.count == 1 { return candidates[0] }
        let narrowed = candidates.filter(tieBreak)
        return narrowed.count == 1 ? narrowed[0] : nil
    }

    private mutating func reconcile(_ observed: ObservedDevice, in homeID: UUID, roomID: UUID?) {
        let observedFeatures = observed.features
        let accessoryAddresses = observed.accessories.compactMap(\.uniqueIdentifier)
        let candidates = state.devices.filter {
            $0.homeID == homeID && !claimedDevices.contains($0.id)
                && Self.isSameDevice(observed: observedFeatures, stored: state.features[$0.id] ?? [:])
        }
        let known = pick(candidates) { device in
            state.addresses[device.id]?.contains { $0.level == .accessory && accessoryAddresses.contains($0.identifier) } == true
        }
        let id = known?.id ?? UUID()
        claimedDevices.insert(id)

        let device = DirectoryDevice(
            id: id,
            homeID: homeID,
            name: observed.first.name,
            manufacturer: observed.first.manufacturer,
            model: observed.first.model,
            category: observed.first.category,
            firstSeen: known?.firstSeen ?? now,
            lastSeen: now)
        if let index = state.devices.firstIndex(where: { $0.id == id }) {
            state.devices[index] = device
        } else {
            state.devices.append(device)
        }
        // A feature the adapter did not deliver this time (a failed read of the serial number) stays as it was.
        state.features[id] = (state.features[id] ?? [:]).merging(observedFeatures) { _, new in new }
        state.addresses[id] = accessoryAddresses.map { DirectoryAddress(level: .accessory, identifier: $0) }.sorted()

        if let roomID {
            place(deviceID: id, in: roomID)
        }
        reconcileFunctions(of: observed, deviceID: id)
    }

    // MARK: Placements

    private mutating func place(deviceID: UUID, in roomID: UUID) {
        if let index = state.placements.firstIndex(where: { $0.deviceID == deviceID && $0.until == nil }) {
            guard state.placements[index].roomID != roomID else { return }
            state.placements[index].until = now
        }
        state.placements.append(DirectoryPlacement(id: UUID(), deviceID: deviceID, roomID: roomID, from: now, until: nil))
    }

    // MARK: Functions

    private struct ObservedFunction {
        var kind: DeviceFunctionKind
        var name: String
        var matterEndpointID: String?
        var serviceIdentifier: String?
        var characteristicAddresses: [DirectoryAddress]
    }

    private func observedFunctions(of observed: ObservedDevice) -> [ObservedFunction] {
        observed.accessories.flatMap { accessory in
            accessory.services.compactMap { service -> ObservedFunction? in
                guard !DeviceFunctionKind.isAccessoryInformation(service.type) else { return nil }
                let kind = DeviceFunctionKind(serviceType: service.type)
                    ?? (service.characteristics.contains { $0.mappedType != nil } ? .other : nil)
                guard let kind else { return nil }
                let characteristics = service.characteristics.compactMap { characteristic in
                    characteristic.uniqueIdentifier.map { DirectoryAddress(level: .characteristic, identifier: $0, characteristicType: characteristic.type) }
                }
                return ObservedFunction(kind: kind,
                                        name: service.name,
                                        matterEndpointID: service.matterEndpointID,
                                        serviceIdentifier: service.uniqueIdentifier,
                                        characteristicAddresses: characteristics)
            }
        }
    }

    private mutating func reconcileFunctions(of observed: ObservedDevice, deviceID: UUID) {
        let functions = observedFunctions(of: observed)
        let kindCounts = Dictionary(functions.map { ($0.kind, 1) }, uniquingKeysWith: +)
        var claimed = Set<UUID>()
        for function in functions {
            let stored = state.functions.filter { $0.deviceID == deviceID && !claimed.contains($0.id) }
            let known = recognise(function, among: stored, severalOfKind: (kindCounts[function.kind] ?? 0) > 1)
            let id = known?.id ?? UUID()
            claimed.insert(id)

            let record = DirectoryFunction(id: id, deviceID: deviceID, kind: function.kind, name: function.name, lastSeen: now)
            if let index = state.functions.firstIndex(where: { $0.id == id }) {
                state.functions[index] = record
            } else {
                state.functions.append(record)
            }
            var features = [FeatureName.kind: function.kind.rawValue, FeatureName.name: function.name]
            features[FeatureName.matterEndpointID] = function.matterEndpointID
            state.features[id] = (state.features[id] ?? [:]).merging(features) { _, new in new }
            let service = function.serviceIdentifier.map { [DirectoryAddress(level: .service, identifier: $0)] } ?? []
            state.addresses[id] = (service + function.characteristicAddresses).sorted()
        }
    }

    /// The Matter endpoint where HomeKit delivers one, else the kind, and the name only when the device has several
    /// functions of one kind.
    private func recognise(_ function: ObservedFunction, among stored: [DirectoryFunction], severalOfKind: Bool) -> DirectoryFunction? {
        func serviceTieBreak(_ candidate: DirectoryFunction) -> Bool {
            guard let identifier = function.serviceIdentifier else { return false }
            return state.addresses[candidate.id]?.contains { $0.level == .service && $0.identifier == identifier } == true
        }
        var pool = stored
        if let endpoint = function.matterEndpointID {
            let sameEndpoint = stored.filter { state.features[$0.id]?[FeatureName.matterEndpointID] == endpoint }
            if !sameEndpoint.isEmpty {
                return pick(sameEndpoint, tieBreak: serviceTieBreak)
            }
            // Stored without an endpoint (an adapter that did not send it yet): the endpoint joins the function.
            pool = stored.filter { state.features[$0.id]?[FeatureName.matterEndpointID] == nil }
        }
        let byKind = pool.filter { candidate in
            candidate.kind == function.kind && (!severalOfKind || state.features[candidate.id]?[FeatureName.name] == function.name)
        }
        return pick(byKind, tieBreak: serviceTieBreak)
    }
}

/// Runs the reconciler against a store after each inventory. The directory lives next to the existing key of
/// entities: nothing here touches the history, the home manager or the automations.
struct DirectorySync: Sendable {
    let store: any DeviceDirectoryStore

    func sync(_ inventory: HomeKitInventory, at date: Date) async throws {
        // One sync at a time: the snapshot and the apply are two steps, and a parallel sync would work on a stale snapshot.
        try await SyncGate.shared.run {
            let before = try await store.snapshot()
            let after = DirectoryReconciler.reconcile(inventory, into: before, at: date)
            let changes = after.changes(since: before)
            if !changes.isEmpty {
                try await store.apply(changes)
            }
        }
    }
}
