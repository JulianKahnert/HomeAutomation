//
//  RawReport.swift
//  HAHomeKitModels
//

import Foundation

/// A value as HomeKit reports or takes it, packed in the one small format of the link. Packing is the only
/// translation the adapter does; what the value means is for the AdapterBridge in the server.
public indirect enum RawValue: Sendable, Codable, Hashable {
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case data(Data)
    /// A list of values, e.g. the clusters a Matter endpoint serves.
    case list([RawValue])

    /// The value as a number; a bool is none.
    public var number: Double? {
        switch self {
        case .int(let value): return Double(value)
        case .double(let value): return value
        case .bool, .string, .data, .list: return nil
        }
    }

    /// The value as a whole number; a double counts when it has no fraction.
    public var integer: Int? {
        switch self {
        case .int(let value): return Int(value)
        case .double(let value): return value.rounded() == value && abs(value) < 1e15 ? Int(value) : nil
        case .bool, .string, .data, .list: return nil
        }
    }

    /// The value as a bool; 0 and 1 count too, because HomeKit reports bool characteristics as numbers on some paths.
    public var boolean: Bool? {
        switch self {
        case .bool(let value): return value
        case .int(let value) where value == 0 || value == 1: return value == 1
        case .int, .double, .string, .data, .list: return nil
        }
    }
}

/// The HomeKit addresses of a characteristic: the identifiers of its accessory, service and itself.
/// Valid for one installation of the adapter (the server learns them again from each inventory).
public struct HomeKitAddress: Sendable, Codable, Hashable {
    public var accessory: String
    public var service: String
    public var characteristic: String

    public init(accessory: String, service: String, characteristic: String) {
        self.accessory = accessory
        self.service = service
        self.characteristic = characteristic
    }
}

/// What the adapter passes on for every value it receives or reads: nothing interpreted, nothing filtered.
public struct RawReport: Sendable, Codable, Hashable {
    public var address: HomeKitAddress
    /// The HomeKit characteristic type as UUID text. Not an enum: a vendor type or one the table does not know yet
    /// has to travel as well.
    public var type: String
    /// `nil` when the characteristic holds no value.
    public var value: RawValue?
    public var timestamp: Date

    public init(address: HomeKitAddress, type: String, value: RawValue?, timestamp: Date = Date()) {
        self.address = address
        self.type = type
        self.value = value
        self.timestamp = timestamp
    }
}

/// A write to one characteristic, by its address.
public struct RawWrite: Sendable, Codable, Hashable {
    public var characteristic: String
    public var value: RawValue

    public init(characteristic: String, value: RawValue) {
        self.characteristic = characteristic
        self.value = value
    }
}

/// A write that goes into a scene (an action set of HomeKit) instead of the characteristic itself.
public struct RawSceneEntry: Sendable, Codable, Hashable {
    public var characteristic: String
    public var sceneName: String
    public var value: RawValue

    public init(characteristic: String, sceneName: String, value: RawValue) {
        self.characteristic = characteristic
        self.sceneName = sceneName
        self.value = value
    }
}

/// The two raw read requests of the adapter.
public enum RawReadRequest: Sendable, Codable, Hashable {
    /// A HomeKit characteristic by its address.
    case characteristic(HomeKitAddress)
    /// A Matter attribute. The home is named because the adapter finds the home's Matter controller with it.
    case matterAttribute(MatterAttributeAddress)
}

public struct MatterAttributeAddress: Sendable, Codable, Hashable {
    /// HomeKit's `uniqueIdentifier` of the home.
    public var home: String
    /// The Matter node id as decimal text (it needs all 64 bits).
    public var nodeID: String
    public var endpointID: UInt16
    public var clusterID: UInt32
    public var attributeID: UInt32

    public init(home: String, nodeID: String, endpointID: UInt16, clusterID: UInt32, attributeID: UInt32) {
        self.home = home
        self.nodeID = nodeID
        self.endpointID = endpointID
        self.clusterID = clusterID
        self.attributeID = attributeID
    }
}

/// The characteristic types the server wants subscribed, as UUID text. The adapter keeps the last list and
/// subscribes from it at start; without one it subscribes to nothing.
public struct SubscriptionList: Sendable, Codable, Hashable {
    public var types: [String]

    public init(types: [String]) {
        self.types = types
    }
}
