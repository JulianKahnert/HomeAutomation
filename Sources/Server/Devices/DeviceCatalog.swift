//
//  DeviceCatalog.swift
//  HomeAutomationServer
//

import Foundation
import HAModels

/// The current value of one property (an entity) of a function.
struct FunctionProperty: Sendable, Equatable {
    var functionId: UUID
    var characteristicType: String
    var value: Value?
    var timestamp: Date
    /// When the property last reported, a replay included.
    var lastReport: Date?

    /// The later of the stored report and the change itself.
    var reportedAt: Date { max(lastReport ?? timestamp, timestamp) }
}

/// One page of the history of a function.
struct FunctionHistoryPage: Sendable, Equatable {
    /// Newest first.
    var items: [FunctionReading]
    /// Whether older readings follow.
    var hasMore: Bool
}

/// What the device endpoints read besides the directory: the values stored per function.
protocol FunctionReadStore: Sendable {
    /// The newest value of every entity that hangs on a function.
    func currentProperties() async throws -> [FunctionProperty]
    /// One page, newest first; `from` inclusive, `until` exclusive. The page holds at most `limit` readings, plus the
    /// further ones of the instant it ends on (a timestamp cursor would lose them). `includePrevious` adds the last
    /// reading before `from` to the last page.
    func history(ofFunction functionId: UUID,
                 characteristicType: CharacteristicsType,
                 from: Date?,
                 until: Date?,
                 limit: Int,
                 includePrevious: Bool) async throws -> FunctionHistoryPage
}

extension FunctionReading {
    /// The reading in the shape of the kind's descriptor.
    func value(of type: CharacteristicsType) -> Value? {
        switch ValueDescriptor.descriptor(for: type).shape {
        case .bool: return number.map { .bool($0 != 0) }
        case .number: return number.map { .number($0) }
        case .text: return text.map { .text($0) }
        case .textWithNumber: return text.flatMap { Deadline(caseName: $0, end: number) }.map { .text($0.text) }
        }
    }
}

/// The facts a reachability rule decides on.
struct DeviceFacts: Sendable {
    var hasBattery: Bool
    /// The last report of the battery; `nil` when it never reported.
    var batteryReport: Date?
}

/// One rule of the derived reachability. A device is unreachable as soon as one rule says so; new rules are added to
/// `DeviceReachability.rules`.
protocol ReachabilityRule: Sendable {
    func isUnreachable(_ facts: DeviceFacts, now: Date) -> Bool
}

/// The only rule so far: the last battery report is older than 12 hours (or there is none). A device without a battery
/// has nothing this rule looks at.
struct BatteryReportRule: ReachabilityRule {
    static let maxAge: TimeInterval = 12 * 3600

    func isUnreachable(_ facts: DeviceFacts, now: Date) -> Bool {
        guard facts.hasBattery else { return false }
        guard let report = facts.batteryReport else { return true }
        return now.timeIntervalSince(report) > Self.maxAge
    }
}

enum DeviceReachability {
    static let rules: [any ReachabilityRule] = [BatteryReportRule()]

    static func isReachable(_ facts: DeviceFacts, now: Date) -> Bool {
        !rules.contains { $0.isUnreachable(facts, now: now) }
    }
}

/// Builds the answers of the device endpoints from the directory and the stored values.
struct DeviceCatalog: Sendable {
    let directory: any DeviceDirectoryStore
    let store: any FunctionReadStore
    let now: @Sendable () -> Date

    func devices() async throws -> [DeviceListItem] {
        let snapshot = try await directory.snapshot()
        let properties = try await store.currentProperties()
        let date = now()
        return snapshot.devices.map { Self.item($0, snapshot: snapshot, properties: properties, now: date) }
    }

    func detail(of deviceId: UUID) async throws -> DeviceDetail? {
        let snapshot = try await directory.snapshot()
        guard let device = snapshot.devices.first(where: { $0.id == deviceId }) else { return nil }
        let properties = try await store.currentProperties()
        let functions = snapshot.functions.filter { $0.deviceID == deviceId }
        let functionById = Dictionary(uniqueKeysWithValues: functions.map { ($0.id, $0) })
        let deviceProperties: [DeviceProperty] = properties.compactMap { property in
            guard let function = functionById[property.functionId] else { return nil }
            return DeviceProperty(functionId: function.id,
                                  functionName: function.name,
                                  functionKind: function.kind.rawValue,
                                  valueKind: property.characteristicType,
                                  value: property.value,
                                  timestamp: property.timestamp)
        }
        .sorted { ($0.functionName, $0.valueKind) < ($1.functionName, $1.valueKind) }
        let roomNames = Dictionary(uniqueKeysWithValues: snapshot.rooms.map { ($0.id, $0.name) })
        let placements = snapshot.placements.filter { $0.deviceID == deviceId }.sorted { $0.from < $1.from }.compactMap { placement in
            roomNames[placement.roomID].map { DevicePlacementInfo(roomId: placement.roomID, roomName: $0, from: placement.from, until: placement.until) }
        }
        return DeviceDetail(device: Self.item(device, snapshot: snapshot, properties: properties, now: now()),
                            properties: deviceProperties,
                            placements: placements)
    }

    private static func item(_ device: DirectoryDevice, snapshot: DirectorySnapshot, properties: [FunctionProperty], now: Date) -> DeviceListItem {
        let functions = snapshot.functions.filter { $0.deviceID == device.id }
        let functionIds = Set(functions.map(\.id))
        let battery = properties
            .filter { functionIds.contains($0.functionId) && $0.characteristicType == CharacteristicsType.batterySensor.rawValue }
            .max { $0.timestamp < $1.timestamp }
        let hasBattery = battery != nil || functions.contains { $0.kind == .battery }
        let facts = DeviceFacts(hasBattery: hasBattery, batteryReport: battery?.reportedAt)
        var level: Int?
        if case .number(let number)? = battery?.value { level = Int(number.rounded()) }
        let placement = snapshot.placements.filter { $0.deviceID == device.id && $0.until == nil }.max { $0.from < $1.from }
        let room = placement.flatMap { open in snapshot.rooms.first { $0.id == open.roomID } }
        let zones = room.map { room in snapshot.zones.filter { $0.roomIDs.contains(room.id) }.map(\.name).sorted() } ?? []
        let homeName = snapshot.homes.first { $0.id == device.homeID }?.name ?? ""
        return DeviceListItem(id: device.id,
                              name: device.name,
                              category: device.category,
                              functionKinds: Array(Set(functions.map(\.kind.rawValue))).sorted(),
                              homeId: device.homeID,
                              homeName: homeName,
                              roomId: room?.id,
                              roomName: room?.name,
                              zoneNames: zones,
                              hasBattery: hasBattery,
                              batteryLevel: level,
                              isReachable: DeviceReachability.isReachable(facts, now: now),
                              lastSeen: battery?.reportedAt)
    }
}
