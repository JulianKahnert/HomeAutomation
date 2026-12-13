//
//  MeasuringPointSource+Display.swift
//  Controller
//
//  Where a value comes from: the measuring point of a property, the origin of a change
//

import Foundation
import HAModels

/// Readable names for the source of a value. The names are proper names of devices and jobs, so they are not localized.
enum MeasuringPointSource {
    static let tibberPulse = "Tibber Pulse"

    /// The name of the measuring point (`PropertyKey.name`, ADR-014). A key without a name falls back to the one source
    /// known for its type: the unnamed electricity readings come from the Tibber Pulse.
    static func name(for key: PropertyKey) -> String? {
        if let name = key.name, !name.isEmpty {
            return name
        }
        return defaultName(for: key.type)
    }

    /// The source of an unnamed key by type; `nil` where the type has no single known source.
    static func defaultName(for type: CharacteristicsType) -> String? {
        switch type {
        case .electricityImportReading, .electricityExportReading: tibberPulse
        default: nil
        }
    }

    /// A readable label for the origin of a change: known job origins by name, any other origin as it is.
    static func label(forOrigin origin: String) -> String {
        switch origin {
        case "tibber-pulse": tibberPulse
        case "smgw-han": "Stromzähler (Gateway)"
        default: origin
        }
    }
}
