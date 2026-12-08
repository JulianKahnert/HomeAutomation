//
//  AdapterBridge.swift
//  HomeAutomationServer
//

import Foundation
import HAHomeKitModels
import HAModels
import Logging

/// What the AdapterBridge needs from the adapter, all of it raw (ADR-012). The link to the adapter is behind it
/// (``AdapterLink``); tests put a recording fake there.
protocol RawAdapting: Sendable {
    func write(_ writes: [RawWrite]) async throws
    func addToScene(_ entry: RawSceneEntry) async throws
    func read(_ request: RawReadRequest) async throws -> RawValue?
    /// Replaces the list of characteristic types the adapter subscribes to.
    func setSubscriptions(_ list: SubscriptionList) async throws
}

enum BridgeCommand: Sendable, Equatable {
    case writes([RawWrite])
    case scene(characteristic: String, sceneName: String, value: RawValue)
}

enum AdapterBridgeError: Error, Equatable {
    /// No characteristic of the inventory is this property, or more than one is.
    case noCharacteristic(PropertyKey)
    case missingMetadata(PropertyKey)
    case unknownThermostat(Thermostat)
    /// The adapter answered with nothing, or with something the question does not allow.
    case unusableAnswer
    /// No adapter is connected, so the command went nowhere.
    case noAdapter
}

/// The one part of the server that knows HomeKit's vocabulary: type identifiers, value conversion, a colour made of
/// three raw reports, vendor characteristics. It turns a raw report into the item of a property, and a command into
/// the writes to HomeKit addresses; nothing else in the server names a HomeKit type.
///
/// The values it makes are kept under the key of their property (`PropertyKey`: the function behind the service plus the
/// type); the directory says where each one stands now (`Place`), and the bridge hands that place to the event with each
/// report: the place is resolved once, on arrival (ADR-011).
actor AdapterBridge: FunctionDirectory {
    private struct Known {
        /// The identifier of the HomeKit service the characteristic belongs to: the directory knows the function by it.
        var service: String
        var type: CharacteristicsType?
        var address: HomeKitAddress
        var characteristicType: String
        var isReadable: Bool
        var isWritable: Bool
        var minimumValue: Double?
        var maximumValue: Double?
    }

    /// A thermostat paired over Matter: where its valve position and offset are read.
    private struct MatterThermostat {
        var deviceName: String
        /// The identifier of its heating service: the directory knows the function by it.
        var service: String
        var home: String
        var nodeID: String
    }

    private struct ColorParts {
        var hue: RawValue?
        var saturation: RawValue?
        var brightness: RawValue?
    }

    private let log = Logger(label: "AdapterBridge")
    private let rules: HomeKitRules
    private let adapter: (any RawAdapting)?
    private let emit: @Sendable (HomeEvent) -> Void

    /// The directory in memory: every property of the last inventory with where it stands now (ADR-010). A question
    /// scans it; nothing is indexed.
    private var directory: [FunctionEntry] = []
    /// The inventory and the directory snapshot the entries were built from; either one changing rebuilds them.
    private var lastInventory: HomeKitInventory?
    private var placed: DirectorySnapshot?
    /// `placed` as the lookups read it: where a service stands now. Built with each directory snapshot, so a report finds the
    /// place at the moment it arrives, not the one of the last inventory.
    private var view: ServicePlaces?
    private var levelDirectory = LevelDirectory()
    private var placeByKey: [PropertyKey: Place] = [:]
    /// Where each function stands: a property the server owns on a function (its deadline) has no characteristic.
    private var placeByFunction: [PropertyOwner: Place] = [:]
    /// By the identifier of the characteristic.
    private var known: [String: Known] = [:]
    /// By the identifier of the service.
    private var characteristicsOfService: [String: [String]] = [:]
    private var colors: [String: ColorParts] = [:]
    private var thermostatList: [MatterThermostat] = []
    /// Whether endpoint 1 of a Matter node has the Thermostat cluster; fixed while the accessory stays paired.
    private var isThermostatByNode: [String: Bool] = [:]

    init(rules: HomeKitRules = .standard, adapter: (any RawAdapting)? = nil, emit: @escaping @Sendable (HomeEvent) -> Void) {
        self.rules = rules
        self.adapter = adapter
        self.emit = emit
    }

    /// The types the adapter has to subscribe to with these rules.
    var subscriptions: SubscriptionList {
        SubscriptionList(types: rules.subscribedTypes)
    }

    /// Every property of the directory, in a stable order.
    func entries() async -> [FunctionEntry] {
        directory
    }

    /// The homes and rooms of the directory.
    func levels() async -> LevelDirectory {
        levelDirectory
    }

    func place(of key: PropertyKey) async -> Place? {
        if case .function = key.owner { return placeByKey[key] ?? (key.isServerOwned ? placeByFunction[key.owner] : nil) }
        return levelDirectory.place(of: key.owner)
    }

    /// The properties of an inventory by where they stand: each row with a type of ours is one, a characteristic that
    /// two rows of one service share (a colour made of three) counts once.
    ///
    /// Home, room, device and function are the directory's (ADR-010): the room is the open placement, the device the
    /// merged device (the doorbell is one), the function the one behind the service. A service the directory does not
    /// know (yet), or no directory at all, makes no property: a value needs the function it hangs on.
    static func entries(in inventory: HomeKitInventory, rules: HomeKitRules, directory: DirectorySnapshot? = nil) -> [FunctionEntry] {
        guard let directory else { return [] }
        let view = ServicePlaces(directory)
        var seen = Set<PropertyKey>()
        var entries: [FunctionEntry] = []
        for row in inventory.rows {
            guard let type = rules.type(characteristic: row.characteristic.type,
                                        serviceType: row.service.type,
                                        isBoolFormat: row.characteristic.format == "bool"),
                  let identifier = row.service.uniqueIdentifier, let known = view.place(ofService: identifier) else { continue }
            let key = PropertyKey(function: FunctionID(known.functionId), type: type)
            guard seen.insert(key).inserted else { continue }
            entries.append(FunctionEntry(key: key, place: known.place, deviceID: DeviceID(known.deviceId)))
        }
        // The valve and the offset of a Matter thermostat are read over Matter attributes, HomeKit lists no characteristic
        // for them; without an entry their readings would find no place and be dropped.
        for row in inventory.rows where row.accessory.matterNodeID != nil && HomeKitRules.isHeatingService(row.service.type) {
            guard let identifier = row.service.uniqueIdentifier, let known = view.place(ofService: identifier) else { continue }
            for type in [CharacteristicsType.valvePosition, .temperatureCalibration] {
                let key = PropertyKey(function: FunctionID(known.functionId), type: type)
                guard seen.insert(key).inserted else { continue }
                entries.append(FunctionEntry(key: key, place: known.place, deviceID: DeviceID(known.deviceId)))
            }
        }
        return entries.sorted { ($0.place.home, $0.place.room?.name ?? "", $0.place.device ?? "", $0.place.function ?? "", $0.type.rawValue)
            < ($1.place.home, $1.place.room?.name ?? "", $1.place.device ?? "", $1.place.function ?? "", $1.type.rawValue)
        }
    }

    /// Builds what the lookups read from a directory snapshot and the inventory: the properties, where each stands, the
    /// homes and rooms.
    private func rebuild() {
        if let placed {
            view = ServicePlaces(placed)
            levelDirectory = LevelDirectory(homes: placed.homes.map { .init(id: HomeID($0.id), name: HomeName($0.name)) },
                                            rooms: placed.rooms.map { .init(id: RoomID($0.id), home: HomeID($0.homeID), name: RoomName($0.name)) })
        } else {
            view = nil
            levelDirectory = LevelDirectory()
        }
        if let lastInventory {
            directory = Self.entries(in: lastInventory, rules: rules, directory: placed)
        }
        placeByKey = ServicePlaces.unique(directory.map { ($0.key, $0.place) }, of: "properties")
        placeByFunction = Dictionary(directory.map { ($0.key.owner, $0.place) }, uniquingKeysWith: { first, _ in first })
    }

    /// The key of the property of a characteristic: the function behind its service and its type.
    private func key(of info: Known) -> PropertyKey? {
        guard let type = info.type, let function = view?.place(ofService: info.service)?.functionId else { return nil }
        return PropertyKey(function: FunctionID(function), type: type)
    }

    /// Takes the directory from an inventory and the addresses without pushing subscriptions: the stored inventory a server start reads, so
    /// the automations see the devices before the adapter has connected.
    func loadDirectory(from inventory: HomeKitInventory, directory snapshot: DirectorySnapshot? = nil) {
        lastInventory = inventory
        placed = snapshot
        rebuild()
        learnAddresses(from: inventory)
    }

    /// Takes the directory the server just built from the inventory: rooms, devices and functions as the directory
    /// knows them now.
    func apply(directory snapshot: DirectorySnapshot) {
        placed = snapshot
        rebuild()
    }

    /// Learns the addresses and metadata of an inventory and hands the adapter the list of types to subscribe.
    func update(inventory: HomeKitInventory) async {
        lastInventory = inventory
        rebuild()
        learnAddresses(from: inventory)
        await pushSubscriptions()
    }

    /// Learns the addresses of the characteristics, so raw reports are known before the first handshake sync.
    private func learnAddresses(from inventory: HomeKitInventory) {
        known = [:]
        characteristicsOfService = [:]
        thermostatList = Self.matterThermostats(in: inventory)
        for row in inventory.rows {
            guard let identifier = row.characteristic.uniqueIdentifier,
                  let accessoryID = row.accessory.uniqueIdentifier,
                  let serviceID = row.service.uniqueIdentifier else { continue }
            let type = rules.type(characteristic: row.characteristic.type,
                                  serviceType: row.service.type,
                                  isBoolFormat: row.characteristic.format == "bool")
            known[identifier] = Known(
                service: serviceID,
                type: type,
                address: HomeKitAddress(accessory: accessoryID, service: serviceID, characteristic: identifier),
                characteristicType: row.characteristic.type,
                isReadable: row.characteristic.isReadable,
                isWritable: row.characteristic.isWritable,
                minimumValue: row.characteristic.minimumValue,
                maximumValue: row.characteristic.maximumValue)
            characteristicsOfService[serviceID, default: []].append(identifier)
        }
    }

    /// The Matter accessories with a heating service, which the transitional valve poll reads.
    private static func matterThermostats(in inventory: HomeKitInventory) -> [MatterThermostat] {
        var result: [MatterThermostat] = []
        for home in inventory.homes {
            guard let homeID = home.uniqueIdentifier else { continue }
            for room in home.rooms {
                for accessory in room.accessories {
                    guard let nodeID = accessory.matterNodeID,
                          let heating = accessory.services.first(where: { HomeKitRules.isHeatingService($0.type) }) else { continue }
                    guard let service = heating.uniqueIdentifier else { continue }
                    result.append(MatterThermostat(deviceName: accessory.name, service: service, home: homeID, nodeID: nodeID))
                }
            }
        }
        return result
    }

    /// Sends the list of types to subscribe; the adapter keeps it and can be given a new one at any time.
    func pushSubscriptions() async {
        do {
            try await adapter?.setSubscriptions(subscriptions)
        } catch {
            log.warning("Failed to hand the subscription list to the adapter", metadata: ["error": "\(error)"])
        }
    }

    // MARK: Reports

    /// The items a raw report makes, in the order of the event stream. A report of an unknown or unmapped
    /// characteristic makes none.
    func items(for report: RawReport) -> [EntityStorageItem] {
        let identifier = report.address.characteristic
        guard let info = known[identifier] else {
            log.warning("Raw report of a characteristic outside the inventory", metadata: ["characteristic": "\(identifier)", "type": "\(report.type)"])
            return []
        }
        var items: [EntityStorageItem] = []
        if let item = item(for: info, raw: report.value, timestamp: report.timestamp) {
            items.append(item)
        }
        // A colour is made of three raw reports: any of them changes it.
        if let colorItem = updateColor(report: report, service: report.address.service) {
            items.append(colorItem)
        }
        return items
    }

    /// Emits the items of a raw report as changes of the event stream.
    func receive(_ report: RawReport) {
        for item in items(for: report) {
            // The place of the property now, resolved once here; a property the directory does not know yet has none.
            guard let place = placeByKey[item.key] else {
                log.warning("Report of a property the directory does not know, it reaches no automation", metadata: ["key": "\(item.key)", "type": "\(item.key.type.rawValue)"])
                continue
            }
            emit(.change(Reading(item, place: place)))
        }
    }

    /// Emits the items of the raw reports the adapter sent, in order.
    func receive(_ reports: [RawReport]) {
        for report in reports {
            receive(report)
        }
    }

    private func item(for info: Known, raw: RawValue?, timestamp: Date) -> EntityStorageItem? {
        guard let key = key(of: info), let type = info.type, type != .color else { return nil }
        let context = RawValueMapping.Context(characteristicType: info.characteristicType,
                                              minimumValue: info.minimumValue,
                                              maximumValue: info.maximumValue)
        guard let value = RawValueMapping.value(type, raw: raw, context: context),
              let item = EntityStorageItem(key: key, timestamp: timestamp, value: value) else {
            // A value that does not fit still shows that the entity is alive.
            log.warning("Unusable raw value, stored as nil", metadata: ["key": "\(key)", "raw": "\(String(describing: raw))"])
            return EntityStorageItem(key: key, timestamp: timestamp)
        }
        return item
    }

    private func updateColor(report: RawReport, service: String) -> EntityStorageItem? {
        let type = report.type.uppercased()
        var parts = colors[service] ?? ColorParts()
        switch type {
        case HomeKitCharacteristicType.hue.rawValue: parts.hue = report.value
        case HomeKitCharacteristicType.saturation.rawValue: parts.saturation = report.value
        case HomeKitCharacteristicType.brightness.rawValue: parts.brightness = report.value
        default: return nil
        }
        colors[service] = parts
        guard let hueID = characteristicsOfService[service]?.first(where: { known[$0]?.type == .color }),
              let hueInfo = known[hueID], let key = key(of: hueInfo) else { return nil }
        guard parts.hue != nil else { return nil }
        let context = RawValueMapping.Context(characteristicType: hueInfo.characteristicType,
                                              saturation: parts.saturation,
                                              brightness: parts.brightness)
        guard let value = RawValueMapping.value(.color, raw: parts.hue, context: context) else { return nil }
        return EntityStorageItem(key: key, timestamp: report.timestamp, value: value)
    }

    // MARK: Reads

    /// The item of a characteristic read on request (a periodic query asks for it); the adapter's answer is raw.
    /// - Throws: ``AdapterBridgeError/noAdapter`` while no adapter is connected, like every read and write.
    func read(key: PropertyKey, now: Date = Date()) async throws -> EntityStorageItem? {
        guard let adapter else { throw AdapterBridgeError.noAdapter }
        let matches = known.values.filter { $0.type != nil && self.key(of: $0) == key }
        guard matches.count == 1, let info = matches.first else { throw AdapterBridgeError.noCharacteristic(key) }
        let raw = try await adapter.read(.characteristic(info.address))
        return item(for: info, raw: raw, timestamp: now)
    }

    /// Reads every readable property, a few at a time, as the items an automation sees; one that fails is left out.
    func readAll(now: Date = Date()) async throws -> [EntityStorageItem] {
        try await read(known.values.filter { $0.isReadable && $0.type != nil }, now: now)
    }

    /// Reads every readable property of these kinds, as the items an automation sees; one that does not answer is left
    /// out. A query automation asks for what HomeKit does not report by itself (battery, temperature, humidity).
    func read(kinds: [CharacteristicsType], now: Date = Date()) async throws -> [EntityStorageItem] {
        let wanted = Set(kinds)
        return try await read(known.values.filter { $0.isReadable && ($0.type.map(wanted.contains) ?? false) }, now: now)
    }

    private static let readWidth = 8

    private func read(_ infos: [Known], now: Date) async throws -> [EntityStorageItem] {
        guard let adapter else { throw AdapterBridgeError.noAdapter }
        let log = log
        var items: [EntityStorageItem] = []
        var pending = infos[...].makeIterator()
        await withTaskGroup(of: (Known, RawValue?)?.self) { group in
            func addNext() -> Bool {
                guard let info = pending.next() else { return false }
                group.addTask {
                    do {
                        return (info, try await adapter.read(.characteristic(info.address)))
                    } catch {
                        // One property that does not answer is left out; the others still count.
                        log.warning("A property did not answer a read", metadata: ["characteristic": "\(info.characteristicType)", "error": "\(error)"])
                        return nil
                    }
                }
                return true
            }
            var started = 0
            while started < Self.readWidth, addNext() { started += 1 }
            while let result = await group.next() {
                if let (info, raw) = result {
                    // A colour is made of three reports: it comes from the reports, not from one read.
                    if let item = item(for: info, raw: raw, timestamp: now) { items.append(item) }
                }
                _ = addNext()
            }
        }
        return items
    }

    // MARK: Thermostats over Matter

    /// The Matter thermostats of the inventory.
    var thermostats: [Thermostat] {
        thermostatList.filter { isThermostatByNode[$0.nodeID] != false }.compactMap { match in
            function(of: match).map { Thermostat(function: $0, name: match.deviceName) }
        }
    }

    /// The function behind the heating service of a thermostat; `nil` while the directory does not know the service.
    private func function(of match: MatterThermostat) -> FunctionID? {
        view?.place(ofService: match.service).map { FunctionID($0.functionId) }
    }

    /// Reads the valve position and temperature offset of one Eve Thermo paired over Matter (HomeKit does not show
    /// them there) as the items of `valvePosition` and `temperatureCalibration`.
    /// - Throws: when no adapter is connected, the thermostat is unknown or does not answer; a Matter node that is no thermostat gives no items.
    func read(_ thermostat: Thermostat, now: Date = Date()) async throws -> [EntityStorageItem] {
        guard let adapter else { throw AdapterBridgeError.noAdapter }
        guard let match = thermostatList.first(where: { function(of: $0) == thermostat.function }) else {
            throw AdapterBridgeError.unknownThermostat(thermostat)
        }
        func request(_ cluster: UInt32, _ attribute: UInt32) -> RawReadRequest {
            .matterAttribute(MatterAttributeAddress(home: match.home,
                                                    nodeID: match.nodeID,
                                                    endpointID: EveMatterAttributes.endpointID,
                                                    clusterID: cluster,
                                                    attributeID: attribute))
        }

        if isThermostatByNode[match.nodeID] == nil {
            let clusters = try await adapter.read(request(EveMatterAttributes.descriptorClusterID, EveMatterAttributes.serverListAttributeID))
            guard case .list(let ids)? = clusters else { throw AdapterBridgeError.unusableAnswer }
            isThermostatByNode[match.nodeID] = ids.contains { $0.integer == Int(EveMatterAttributes.thermostatClusterID) }
        }
        guard isThermostatByNode[match.nodeID] == true else { return [] }

        guard let rawValve = try await adapter.read(request(EveMatterAttributes.eveClusterID, EveMatterAttributes.valvePositionAttributeID)) else {
            throw AdapterBridgeError.unusableAnswer
        }
        // The offset is a bonus: a missing answer must not hide the valve position.
        let rawCalibration: RawValue?
        do {
            rawCalibration = try await adapter.read(request(EveMatterAttributes.thermostatClusterID, EveMatterAttributes.localTemperatureCalibrationAttributeID))
        } catch {
            log.debug("Eve valve offset not read, only the position is reported", metadata: ["thermostat": "\(thermostat)", "error": "\(error)"])
            rawCalibration = nil
        }

        var items: [EntityStorageItem] = []
        let function = thermostat.function
        if let percent = RawValueMapping.valvePercent(fromMatter: rawValve) {
            let key = PropertyKey(function: function, type: .valvePosition)
            if let item = EntityStorageItem(key: key, timestamp: now, value: .number(Double(percent))) { items.append(item) }
        } else {
            log.warning("Eve valve position out of range, skipped", metadata: ["thermostat": "\(thermostat)", "rawValue": "\(rawValve)"])
        }
        if let rawCalibration, let offset = RawValueMapping.calibrationInC(fromMatter: rawCalibration) {
            let key = PropertyKey(function: function, type: .temperatureCalibration)
            if let item = EntityStorageItem(key: key, timestamp: now, value: .number(offset)) { items.append(item) }
        }
        return items
    }

    // MARK: Commands

    /// Resolves a command to the raw writes the adapter performs. The one command path of ADR-003 stays; only the
    /// last step, from the property to the HomeKit address, is here.
    func command(for action: HomeManagableAction) throws -> BridgeCommand {
        let key = action.key
        let matches = known.values.filter { $0.type == key.type && self.key(of: $0) == key && $0.isWritable }
        guard matches.count == 1, let target = matches.first else { throw AdapterBridgeError.noCharacteristic(key) }
        let identifier = target.address.characteristic

        switch action {
        case .turnOn, .setHeating(_, active: true), .setValve(_, active: true):
            return .writes([RawWrite(characteristic: identifier, value: .bool(true))])
        case .turnOff, .setHeating(_, active: false), .setValve(_, active: false):
            return .writes([RawWrite(characteristic: identifier, value: .bool(false))])
        case .setBrightness(_, let value):
            guard let minimum = target.minimumValue, let maximum = target.maximumValue else { throw AdapterBridgeError.missingMetadata(key) }
            let adjusted = Float(minimum) + value * (Float(maximum) - Float(minimum))
            return .writes([RawWrite(characteristic: identifier, value: .int(Int64(adjusted)))])
        case .setColorTemperature(_, let value):
            guard let minimum = target.minimumValue, let maximum = target.maximumValue else { throw AdapterBridgeError.missingMetadata(key) }
            let adjusted = Float(minimum) + (1 - value) * (Float(maximum) - Float(minimum))
            return .writes([RawWrite(characteristic: identifier, value: .int(Int64(adjusted)))])
        case .setRGB(_, rgb: let rgb):
            let hsv = hsv(from: rgb)
            var writes: [RawWrite] = []
            // the colour sometimes only changes when the saturation was written too
            let siblings = characteristicsOfService[target.address.service] ?? []
            if let saturation = siblings.first(where: { known[$0]?.characteristicType.uppercased() == HomeKitCharacteristicType.saturation.rawValue }) {
                writes.append(RawWrite(characteristic: saturation, value: .int(Int64(Int(hsv.s * 100)))))
            }
            writes.append(RawWrite(characteristic: identifier, value: .double(Double(hsv.h))))
            return .writes(writes)
        case .lockDoor:
            return .writes([RawWrite(characteristic: identifier, value: .int(1))])
        case .setTargetTemperature(_, let celsius):
            var clamped = celsius
            if let minimum = target.minimumValue { clamped = max(clamped, minimum) }
            if let maximum = target.maximumValue { clamped = min(clamped, maximum) }
            return .writes([RawWrite(characteristic: identifier, value: .double(clamped))])
        case .addEntityToScene(_, let sceneName, let targetValue):
            let value: RawValue
            switch targetValue {
            case .on: value = .bool(true)
            case .off: value = .bool(false)
            case .lockDoor: value = .int(1)
            }
            return .scene(characteristic: identifier, sceneName: sceneName, value: value)
        }
    }

    /// Sends a command to the adapter.
    func perform(_ action: HomeManagableAction) async throws {
        let command = try command(for: action)
        // A command without an adapter must fail, not report success: the caller keeps it for a retry.
        guard let adapter else { throw AdapterBridgeError.noAdapter }
        switch command {
        case .writes(let writes):
            try await adapter.write(writes)
        case .scene(let characteristic, let sceneName, let value):
            try await adapter.addToScene(RawSceneEntry(characteristic: characteristic, sceneName: sceneName, value: value))
        }
    }
}
