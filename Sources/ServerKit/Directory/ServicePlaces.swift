//
//  DirectoryView.swift
//  HomeAutomationServer
//

import Foundation
import HAModels
import Logging

/// A snapshot of the directory read the way a report reads it: where a service stands now.
struct ServicePlaces: Sendable {
    /// Where a service stands, with the ids of its function and its device.
    struct Known: Sendable, Equatable {
        var place: HAModels.Place
        var functionId: UUID
        var deviceId: UUID
    }

    private let functionByService: [String: DirectoryFunction]
    private let devices: [UUID: DirectoryDevice]
    private let homes: [UUID: String]
    private let rooms: [UUID: String]
    private let openPlacement: [UUID: UUID]

    init(_ snapshot: DirectorySnapshot) {
        let functions = Self.unique(snapshot.functions.map { ($0.id, $0) }, of: "functions")
        var byService: [String: DirectoryFunction] = [:]
        for (owner, addresses) in snapshot.addresses {
            guard let function = functions[owner] else { continue }
            for address in addresses where address.level == .service { byService[address.identifier] = function }
        }
        functionByService = byService
        devices = Self.unique(snapshot.devices.map { ($0.id, $0) }, of: "devices")
        homes = Self.unique(snapshot.homes.map { ($0.id, $0.name) }, of: "homes")
        rooms = Self.unique(snapshot.rooms.map { ($0.id, $0.name) }, of: "rooms")
        var open: [UUID: (room: UUID, from: Date)] = [:]
        for placement in snapshot.placements where placement.until == nil {
            if let current = open[placement.deviceID], current.from >= placement.from { continue }
            open[placement.deviceID] = (placement.roomID, placement.from)
        }
        openPlacement = open.mapValues(\.room)
    }

    /// The pairs as a dictionary; a key that comes twice keeps its first value and is logged, as it means a broken snapshot.
    static func unique<Key: Hashable & Sendable, Value>(_ pairs: [(Key, Value)], of what: String) -> [Key: Value] {
        var result: [Key: Value] = [:]
        for (key, value) in pairs {
            if result[key] != nil {
                Logger(label: "ServicePlaces").warning("The directory names a key twice, the first one counts", metadata: ["kind": "\(what)", "key": "\(key)"])
            } else {
                result[key] = value
            }
        }
        return result
    }

    /// The place of the function that holds a HomeKit service; `nil` for a service the directory has not seen, or one
    /// of a function without a device.
    func place(ofService identifier: String) -> Known? {
        guard let function = functionByService[identifier], let deviceID = function.deviceID, let device = devices[deviceID],
              let home = homes[device.homeID] else { return nil }
        let place = Place(home: HomeName(home),
                          room: openPlacement[deviceID].flatMap { rooms[$0] }.map { RoomName($0) },
                          device: DeviceName(device.name),
                          function: FunctionName(function.name))
        return Known(place: place, functionId: function.id, deviceId: deviceID)
    }
}
