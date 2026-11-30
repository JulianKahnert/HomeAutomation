//
//  Thermostat.swift
//  HAModels
//

import Foundation

/// One thermostat valve device the server can read over Matter: the function behind its heating service, with the name
/// of its device for logs. It identifies nothing by name, so a renamed or moved device is still the same thermostat.
public struct Thermostat: Hashable, Sendable, Codable, CustomStringConvertible {
    public let function: FunctionID
    /// The name of the device, for logs only.
    public let name: String

    public init(function: FunctionID, name: String) {
        self.function = function
        self.name = name
    }

    public var description: String { "\(name) [\(function)]" }
}
