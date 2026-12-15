//
//  RawValueMapping.swift
//  HomeAutomationServer
//

import Foundation
import HAHomeKitModels
import HAModels

/// Turns the raw value HomeKit reports for a characteristic into the ``Value`` of its property: a pure function
/// of our type and what HomeKit said, tested against recorded raw reports without HomeKit.
enum RawValueMapping {
    /// What the mapping needs besides the value.
    struct Context {
        var characteristicType: String
        var minimumValue: Double?
        var maximumValue: Double?
        /// The values of the `Saturation` and `Brightness` characteristics of the same service, for a colour.
        var saturation: RawValue?
        var brightness: RawValue?
    }

    /// The value for `raw`; `nil` when it is not what the characteristic promises.
    static func value(_ type: CharacteristicsType, raw: RawValue?, context: Context) -> Value? {
        switch type {
        case .motionSensor:
            if context.characteristicType.uppercased() == HomeKitCharacteristicType.occupancyDetected.rawValue {
                return .bool(raw?.integer == 1)
            }
            return raw?.boolean.map { .bool($0) }
        case .lightSensor, .temperatureSensor, .relativeHumiditySensor:
            return raw?.number.map { .number($0) }
        case .switcher:
            return raw?.boolean.map { .bool($0) }
        case .contactSensor:
            // 0 detected (closed), 1 not detected (open)
            guard let state = raw?.integer, (0...1).contains(state) else { return nil }
            return .bool(state != 0)
        case .lock:
            // 0 unsecured, 1 secured, 2 jammed, 3 unknown
            guard let state = raw?.integer, (0...3).contains(state) else { return nil }
            return .bool(state == 1)
        case .batterySensor:
            return raw?.integer.map { .number(Double($0)) }
        case .heating, .valve:
            // 0 inactive / not in use, 1 active / in use
            guard let state = raw?.integer, (0...1).contains(state) else { return nil }
            return .bool(state == 1)
        case .brightness, .airQualitySensor:
            return raw?.integer.map { .number(Double($0)) }
        case .colorTemperature:
            return colorTemperature(mired: raw?.integer, context: context)
        case .color:
            return color(hue: raw?.number, context: context)
        case .carbonDioxideSensorId:
            return raw?.number.map { .number(Double(Int($0))) }
        case .pmDensitySensor, .targetTemperature:
            return raw?.number.map { .number($0) }
        case .heatingMode:
            guard let rawMode = raw?.integer,
                  let mode = heatingMode(rawValue: rawMode, characteristicType: context.characteristicType) else { return nil }
            return .number(Double(mode.rawValue))
        case .valvePosition:
            return raw?.number.map { .number(Double(Int($0))) }
        case .temperatureCalibration, .energyPrice, .deadline, .fireplaceState, .fireplaceQuestion,
             .heatingSetPoint, .hotWaterTemperature, .waterPressure, .gasMeterReading,
             .electricityImportReading, .electricityExportReading, .genericTemperature,
             .energyDelivered, .genericState:
            return nil
        }
    }

    /// Converts the raw value of a mode characteristic, whose two HAP types number their states differently.
    /// `TargetHeatingCoolingState`: 0 off, 1 heat, 2 cool, 3 auto. `TargetHeaterCoolerState`: 0 auto, 1 heat, 2 cool
    /// (off is `Active = 0` there, stored as `.heating`).
    static func heatingMode(rawValue: Int, characteristicType: String) -> HeatingMode? {
        switch characteristicType.uppercased() {
        case HomeKitCharacteristicType.targetHeatingCooling.rawValue:
            return HeatingMode(rawValue: rawValue)
        case HomeKitCharacteristicType.targetHeaterCoolerState.rawValue:
            switch rawValue {
            case 0: return .auto
            case 1: return .heat
            case 2: return .cool
            default: return nil
            }
        default:
            return nil
        }
    }

    /// HomeKit reports the colour temperature in mired; 0 is warm and 1 cold, the same scale `setColorTemperature` uses.
    private static func colorTemperature(mired: Int?, context: Context) -> Value? {
        guard let mired, let minimumValue = context.minimumValue, let maximumValue = context.maximumValue else { return nil }
        let minimum = Float(minimumValue)
        let range = Float(maximumValue) - minimum
        guard range > 0 else { return nil }
        // Invert: a lower mired is colder light.
        return .number(Double(1 - (Float(mired) - minimum) / range))
    }

    /// Hue in degrees, with the saturation and brightness (percent) of the same service, as the "r g b" text of the value.
    private static func color(hue: Double?, context: Context) -> Value? {
        guard let hue else { return nil }
        let saturation = Float(context.saturation?.number ?? 100) / 100
        let brightness = Float(context.brightness?.number ?? 100) / 100
        let color = rgb(h: Float(hue) / 360, s: saturation, v: brightness)
        return .text("\(color.red) \(color.green) \(color.blue)")
    }

    // MARK: Eve over Matter

    /// The valve position for a raw Matter attribute value, `nil` when it is outside 0...100 percent.
    static func valvePercent(fromMatter raw: RawValue) -> Int? {
        guard let value = raw.integer, (0...100).contains(value) else { return nil }
        return value
    }

    /// The temperature offset in Celsius for a raw `LocalTemperatureCalibration`, `nil` outside int8 or for -128
    /// (int8 attributes use it as "no value").
    static func calibrationInC(fromMatter raw: RawValue) -> Double? {
        guard let value = raw.integer, (-127...127).contains(value) else { return nil }
        return Double(value) / 10
    }
}
