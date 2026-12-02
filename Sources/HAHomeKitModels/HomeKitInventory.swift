//
//  HomeKitInventory.swift
//  HAModels
//

import Foundation
import HAModels

/// Everything HomeKit knows, built from HomeKit's own model and not from our mapping: homes, their rooms, the
/// accessories of a room, their services and characteristics. The server pulls it from the adapter and keeps it
/// in the `homekitInventory` table, so questions like "which contact sensor is missing from the automations"
/// can be answered with a query.
public struct HomeKitInventory: Sendable, Codable, Hashable {
    public var homes: [Home]

    public init(homes: [Home]) {
        self.homes = homes
    }

    public struct Home: Sendable, Codable, Hashable {
        public var name: String
        public var rooms: [Room]
        /// The zones of the home; a room can be in several or none. Empty from an adapter that does not send them.
        public var zones: [Zone]
        /// HomeKit's `uniqueIdentifier`: an address, valid for one installation of the adapter.
        public var uniqueIdentifier: String?

        public init(name: String, rooms: [Room], zones: [Zone] = [], uniqueIdentifier: String? = nil) {
            self.name = name
            self.rooms = rooms
            self.zones = zones
            self.uniqueIdentifier = uniqueIdentifier
        }

        private enum CodingKeys: String, CodingKey { case name, rooms, zones, uniqueIdentifier }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            rooms = try container.decode([Room].self, forKey: .rooms)
            zones = try container.decodeIfPresent([Zone].self, forKey: .zones) ?? []
            uniqueIdentifier = try container.decodeIfPresent(String.self, forKey: .uniqueIdentifier)
        }
    }

    public struct Zone: Sendable, Codable, Hashable {
        public var name: String
        public var uniqueIdentifier: String?
        /// The `uniqueIdentifier`s of the rooms in the zone.
        public var roomIdentifiers: [String]

        public init(name: String, uniqueIdentifier: String? = nil, roomIdentifiers: [String]) {
            self.name = name
            self.uniqueIdentifier = uniqueIdentifier
            self.roomIdentifiers = roomIdentifiers
        }
    }

    public struct Room: Sendable, Codable, Hashable {
        public var name: String
        public var accessories: [Accessory]
        public var uniqueIdentifier: String?

        public init(name: String, accessories: [Accessory], uniqueIdentifier: String? = nil) {
            self.name = name
            self.accessories = accessories
            self.uniqueIdentifier = uniqueIdentifier
        }
    }

    public struct Accessory: Sendable, Codable, Hashable {
        public var name: String
        public var manufacturer: String?
        public var model: String?
        /// HomeKit's localized category name, e.g. "Sensor".
        public var category: String
        public var isReachable: Bool
        public var services: [Service]
        /// `nil` when the accessory has none; an empty one (IKEA) counts as none.
        public var serialNumber: String?
        /// The Matter node id as decimal text (it needs all 64 bits); `nil` for a HomeKit-only accessory.
        public var matterNodeID: String?
        public var uniqueIdentifier: String?

        public init(
            name: String,
            manufacturer: String? = nil,
            model: String? = nil,
            category: String,
            isReachable: Bool,
            services: [Service],
            serialNumber: String? = nil,
            matterNodeID: String? = nil,
            uniqueIdentifier: String? = nil
        ) {
            let trimmed = serialNumber?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.serialNumber = trimmed?.isEmpty == false ? serialNumber : nil
            self.matterNodeID = matterNodeID
            self.uniqueIdentifier = uniqueIdentifier
            self.name = name
            self.manufacturer = manufacturer
            self.model = model
            self.category = category
            self.isReachable = isReachable
            self.services = services
        }
    }

    public struct Service: Sendable, Codable, Hashable {
        /// The HomeKit service type (a UUID string).
        public var type: String
        /// HomeKit's localized description of the type, e.g. "Contact Sensor".
        public var typeDescription: String
        public var name: String
        public var isPrimary: Bool
        public var characteristics: [Characteristic]
        /// The Matter endpoint as decimal text; `nil` for a HAP accessory.
        public var matterEndpointID: String?
        public var uniqueIdentifier: String?

        public init(
            type: String,
            typeDescription: String,
            name: String,
            isPrimary: Bool,
            characteristics: [Characteristic],
            matterEndpointID: String? = nil,
            uniqueIdentifier: String? = nil
        ) {
            self.matterEndpointID = matterEndpointID
            self.uniqueIdentifier = uniqueIdentifier
            self.type = type
            self.typeDescription = typeDescription
            self.name = name
            self.isPrimary = isPrimary
            self.characteristics = characteristics
        }
    }

    public struct Characteristic: Sendable, Codable, Hashable {
        /// The HomeKit characteristic type (a UUID string).
        public var type: String
        public var typeDescription: String
        public var isReadable: Bool
        public var isNotifiable: Bool
        public var isWritable: Bool
        /// Our type for this characteristic; `nil` when the adapter maps it to none (unmapped or skipped).
        public var mappedType: CharacteristicsType?
        /// The current value as text; `nil` for a write-only characteristic, a failed read or a read that took too long.
        public var value: String?
        public var uniqueIdentifier: String?
        /// HomeKit's metadata of the characteristic, passed on as it is: the server translates and clamps values with it.
        /// `format` is HomeKit's format name (e.g. "bool", "uint8", "float"), `units` its unit name (e.g. "celsius").
        public var format: String?
        public var units: String?
        public var minimumValue: Double?
        public var maximumValue: Double?
        public var stepValue: Double?

        public init(
            type: String,
            typeDescription: String,
            isReadable: Bool,
            isNotifiable: Bool,
            isWritable: Bool,
            mappedType: CharacteristicsType? = nil,
            value: String? = nil,
            uniqueIdentifier: String? = nil,
            format: String? = nil,
            units: String? = nil,
            minimumValue: Double? = nil,
            maximumValue: Double? = nil,
            stepValue: Double? = nil
        ) {
            self.format = format
            self.units = units
            self.minimumValue = minimumValue
            self.maximumValue = maximumValue
            self.stepValue = stepValue
            self.uniqueIdentifier = uniqueIdentifier
            self.type = type
            self.typeDescription = typeDescription
            self.isReadable = isReadable
            self.isNotifiable = isNotifiable
            self.isWritable = isWritable
            self.mappedType = mappedType
            self.value = value
        }
    }
}

public extension HomeKitInventory {
    /// One row per characteristic, with the names of its home, room, accessory and service.
    var rows: [Row] {
        homes.flatMap { home in
            home.rooms.flatMap { room in
                room.accessories.flatMap { accessory in
                    accessory.services.flatMap { service in
                        service.characteristics.map { Row(home: home, room: room, accessory: accessory, service: service, characteristic: $0) }
                    }
                }
            }
        }
    }

    struct Row: Sendable, Hashable {
        public let homeName: String
        public let homeIdentifier: String?
        public let roomName: String
        public let roomIdentifier: String?
        public let accessory: Accessory
        public let service: Service
        public let characteristic: Characteristic

        init(home: Home, room: Room, accessory: Accessory, service: Service, characteristic: Characteristic) {
            homeName = home.name
            homeIdentifier = home.uniqueIdentifier
            roomName = room.name
            roomIdentifier = room.uniqueIdentifier
            var bare = accessory
            bare.services = []
            self.accessory = bare
            var bareService = service
            bareService.characteristics = []
            self.service = bareService
            self.characteristic = characteristic
        }
    }
}

public extension HomeKitInventory {
    /// How much HomeKit has, for one log line.
    struct Summary: Sendable, Equatable, CustomStringConvertible {
        public let homes: Int
        public let rooms: Int
        public let accessories: Int
        public let services: Int
        public let characteristics: Int
        public let unmappedCharacteristics: Int
        public let unreachableAccessories: Int

        public var description: String {
            "homes=\(homes) rooms=\(rooms) accessories=\(accessories) services=\(services) characteristics=\(characteristics) "
                + "mapped=\(characteristics - unmappedCharacteristics) ignored=\(unmappedCharacteristics) (no property: name, firmware, identify, vendor extras) unreachable=\(unreachableAccessories)"
        }
    }

    var summary: Summary {
        let rooms = homes.flatMap(\.rooms)
        let accessories = rooms.flatMap(\.accessories)
        let services = accessories.flatMap(\.services)
        let characteristics = services.flatMap(\.characteristics)
        return Summary(homes: homes.count,
                       rooms: rooms.count,
                       accessories: accessories.count,
                       services: services.count,
                       characteristics: characteristics.count,
                       unmappedCharacteristics: characteristics.filter { $0.mappedType == nil }.count,
                       unreachableAccessories: accessories.filter { !$0.isReachable }.count)
    }

    /// One line per accessory: room, name, manufacturer and model, service types.
    var accessoryLines: [String] {
        homes.flatMap { home in
            home.rooms.flatMap { room in
                room.accessories.map { accessory in
                    let maker = [accessory.manufacturer, accessory.model].compactMap(\.self).joined(separator: " ")
                    let services = accessory.services.map(\.typeDescription).joined(separator: ", ")
                    return "[\(home.name)] \(room.name) / \(accessory.name) (\(maker))\(accessory.isReachable ? "" : " UNREACHABLE"): \(services)"
                }
            }
        }
    }
}

public extension HomeKitInventory {
    /// One row per room of a zone, with the home's identifier; a zone without rooms is one row without a room.
    var zoneRows: [ZoneRow] {
        homes.flatMap { home in
            home.zones.flatMap { zone -> [ZoneRow] in
                let rooms: [String?] = zone.roomIdentifiers.isEmpty ? [nil] : zone.roomIdentifiers
                return rooms.map { ZoneRow(homeIdentifier: home.uniqueIdentifier, zoneIdentifier: zone.uniqueIdentifier, zoneName: zone.name, roomIdentifier: $0) }
            }
        }
    }

    struct ZoneRow: Sendable, Hashable {
        public let homeIdentifier: String?
        public let zoneIdentifier: String?
        public let zoneName: String
        public let roomIdentifier: String?
    }

    /// The inventory as sorted, pretty JSON without the current values (they change all the time), so two dumps
    /// of the same house are equal text and a diff shows only changed features.
    func comparableJSON() throws -> String {
        var copy = self
        for homeIndex in copy.homes.indices {
            for roomIndex in copy.homes[homeIndex].rooms.indices {
                for accessoryIndex in copy.homes[homeIndex].rooms[roomIndex].accessories.indices {
                    for serviceIndex in copy.homes[homeIndex].rooms[roomIndex].accessories[accessoryIndex].services.indices {
                        for characteristicIndex in copy.homes[homeIndex].rooms[roomIndex].accessories[accessoryIndex].services[serviceIndex].characteristics.indices {
                            copy.homes[homeIndex].rooms[roomIndex].accessories[accessoryIndex].services[serviceIndex].characteristics[characteristicIndex].value = nil
                        }
                    }
                }
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // JSONEncoder output is always valid UTF-8; the failable initializer would need a made-up fallback here.
        // swiftlint:disable:next optional_data_string_conversion
        return String(decoding: try encoder.encode(copy), as: UTF8.self)
    }
}
