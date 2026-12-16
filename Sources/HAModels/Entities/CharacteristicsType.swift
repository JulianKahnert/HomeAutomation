//
//  CharacteristicsType.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 18.11.24.
//

public enum CharacteristicsType: String, Sendable, Codable, CaseIterable {
    case motionSensor, lightSensor, batterySensor, contactSensor
    case temperatureSensor, relativeHumiditySensor, carbonDioxideSensorId, pmDensitySensor, airQualitySensor
    case switcher, brightness, colorTemperature, color, valve
    case lock
    case heating
    /// Thermostat target temperature (HomeKit `TargetTemperature` or HeaterCooler `HeatingThresholdTemperature`),
    /// stored in `targetTemperatureInC`.
    case targetTemperature
    /// Thermostat target mode (HomeKit `TargetHeatingCoolingState` or `TargetHeaterCoolerState`), stored in `heatingMode`.
    case heatingMode
    /// Eve valve opening in percent, stored in `valvePositionPercent`.
    case valvePosition
    /// Thermostat temperature offset in Celsius (Matter `LocalTemperatureCalibration`, the Eve app's
    /// "Temperaturabweichung"), stored in `temperatureCalibrationInC`.
    case temperatureCalibration
    /// Electricity price in EUR per kWh, read through `energyPriceInEURPerKWh`.
    case energyPrice
    /// A server-owned deadline (a window's Fensterschließzeit, the fireplace question): none, running until a moment or
    /// overdue, read through `deadline`.
    case deadline
    /// Whether the fireplace burns: a value of the room with the fireplace, set by the server and the app, no device behind it.
    case fireplaceState
    /// The open question "Ist der Kamin noch an?" as a deadline, at the room with the fireplace.
    case fireplaceQuestion
    /// The setpoint an external heating appliance (a boiler or heat pump that regulates itself, no thermostat of ours)
    /// currently targets for a room, in Celsius: a server-owned value of the room, reported by a plugin. Not the plan
    /// target: the room's ``targetTemperature`` is what our plan wants, this is what the appliance does.
    case heatingSetPoint
    /// Measured domestic hot water temperature of an external heating appliance in Celsius: a server-owned value of the home.
    case hotWaterTemperature
    /// Water pressure of the heating circuit of an external heating appliance in bar: a server-owned value of the home.
    case waterPressure
    /// Cumulative reading of a gas meter in cubic metres (m³): a server-owned value of the home, reported by a plugin job
    /// that reads the meter. Never decreases; the consumption is the difference between two readings.
    case gasMeterReading
    /// Cumulative reading of the electricity meter for energy drawn from the grid (Bezug, OBIS 1.8.0) in kilowatt hours:
    /// a server-owned value of the home, reported by a plugin job. Never decreases.
    case electricityImportReading
    /// Cumulative reading of the electricity meter for energy fed into the grid (Einspeisung, OBIS 2.8.0) in kilowatt hours:
    /// a server-owned value of the home, reported by a plugin job. Not the PV yield, what the house uses itself never passes the meter.
    case electricityExportReading
    /// One temperature of a measuring point in Celsius (glossary: Messstelle): a server-owned value of a room or a home,
    /// reported by a plugin job. Several of them on one level are told apart by the name in the ``PropertyKey``.
    case genericTemperature
    /// Energy a source delivered within one period (for example one hour) in kilowatt hours: a server-owned value of the
    /// home, reported by a plugin job with the timestamp of the period. Not a meter reading: it does not accumulate and
    /// may go down. Several of them on one level (heating, hot water) are told apart by the name in the ``PropertyKey``.
    case energyDelivered
    /// One state of an appliance or a system as a text (an operating mode, an operating status): a server-owned value of
    /// the home, reported by a plugin job. Several of them on one level are told apart by the name in the ``PropertyKey``.
    case genericState
}

public extension CharacteristicsType {
    /// Whether the adapter subscribes to HomeKit notifications for this type.
    ///
    /// HomeKit drops notifications (contact sensors first) when there are too many subscriptions, so sensors
    /// that change often or matter little stay unsubscribed. A type reaches the server's history when it is
    /// subscribed or polled, see ``isReported``.
    /// Temperature and humidity are subscribed: without it, a standalone room sensor (an air quality
    /// or temperature sensor) only reaches the history when another HomeKit client happens to read it.
    var isSubscribed: Bool {
        switch self {
        case .motionSensor, .lightSensor, .switcher, .contactSensor, .carbonDioxideSensorId, .brightness, .colorTemperature, .color,
             .temperatureSensor, .relativeHumiditySensor,
             .heating, .targetTemperature, .heatingMode, .valvePosition, .temperatureCalibration:
            return true
        case .energyPrice:
            return false
        case .batterySensor, .valve, .lock, .pmDensitySensor, .airQualitySensor, .deadline, .fireplaceState, .fireplaceQuestion,
             .heatingSetPoint, .hotWaterTemperature, .waterPressure, .gasMeterReading, .electricityImportReading, .electricityExportReading, .genericTemperature,
             .energyDelivered, .genericState:
            return false
        }
    }

    /// Whether the adapter reads this type actively, on every full resync and every ``pollInterval``, instead of
    /// relying on notifications: HomeKit notifications are unreliable for some standalone sensors, and the battery
    /// level is not subscribed at all. The poll is additional to the subscription of temperature and humidity.
    var isPolled: Bool {
        switch self {
        case .batterySensor, .temperatureSensor, .relativeHumiditySensor:
            return true
        default:
            return false
        }
    }

    /// The level a value of this type hangs on when the server itself owns it and no device reports it (glossary:
    /// servereigener Wert): the fireplace on its room, the electricity price on the home, the setpoint of an external heating appliance on its room. `nil` for every other type, which
    /// hangs on a function. A query for it finds the value on that level; for a home-level type the room of the query does
    /// not apply.
    var serverOwnedLevel: PropertyOwner.Level? {
        switch self {
        case .fireplaceState, .fireplaceQuestion, .heatingSetPoint, .genericTemperature: return .room
        case .energyPrice, .hotWaterTemperature, .waterPressure, .gasMeterReading, .electricityImportReading, .electricityExportReading,
             .energyDelivered, .genericState: return .home
        default: return nil
        }
    }

    /// Whether the adapter sends reads of this type to the server (a resync yields them): subscribed or polled types.

    var isReported: Bool {
        isSubscribed || isPolled
    }

    /// The period of the adapter's poll of all ``isPolled`` types.
    static var pollInterval: Duration { .seconds(3 * 3600) }

    /// Whether this type belongs to a thermostat (on/off, target temperature, mode, valve position, temperature offset).
    var isHeatingRelated: Bool {
        switch self {
        case .heating, .targetTemperature, .heatingMode, .valvePosition, .temperatureCalibration:
            return true
        default:
            return false
        }
    }
}
