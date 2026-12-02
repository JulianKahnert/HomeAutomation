//
//  AutomationInfo.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 18.11.25.
//

import Foundation

// Information about automations
//
// This might be used as a DTO between the Server and the Controller.
public struct AutomationInfo: Identifiable, Sendable, Codable, Equatable {
    public let name: String
    public var isActive: Bool
    public var isRunning: Bool
    /// Type name of the automation, e.g. `MotionAtNight`; `nil` from servers that predate it.
    public var type: String?
    public var recordsRuns: Bool
    public var lastRun: AutomationRun?
    /// The properties the automation reads or controls, as the devices answer its queries now.
    public var properties: [AutomationProperty]

    public var id: String { name }

    public init(name: String, isActive: Bool, isRunning: Bool, type: String? = nil, recordsRuns: Bool = true, lastRun: AutomationRun? = nil, properties: [AutomationProperty] = []) {
        self.name = name
        self.isActive = isActive
        self.isRunning = isRunning
        self.type = type
        self.recordsRuns = recordsRuns
        self.lastRun = lastRun
        self.properties = properties
    }
}

/// One property an automation works with: a value of a function of a device, with the names to show it by. The ids open
/// the device or the history; a function without a device has none for the device.
public struct AutomationProperty: Identifiable, Sendable, Codable, Hashable {
    public let functionId: UUID
    public let deviceId: UUID?
    public let deviceName: String
    public let roomName: String
    /// The home the property stands in; `nil` from servers that predate it.
    public let homeName: String?
    /// The raw value of the `CharacteristicsType`.
    public let valueKind: String

    public var id: String { "\(functionId.uuidString)/\(valueKind)" }

    public init(functionId: UUID, deviceId: UUID?, deviceName: String, roomName: String, homeName: String? = nil, valueKind: String) {
        self.functionId = functionId
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.roomName = roomName
        self.homeName = homeName
        self.valueKind = valueKind
    }
}
