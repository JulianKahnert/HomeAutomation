//
//  ValueDescriptor.swift
//  HAModels
//

import Foundation
import Shared

/// What one value kind is: the shape of its value, its constraint and storage rule.
///
/// ``descriptor(for:)`` is the only table and is exhaustive on purpose: a new `CharacteristicsType`
/// does not compile until it has a descriptor.
public struct ValueDescriptor: Sendable, Equatable {
    public enum Shape: Sendable, Equatable {
        case bool, number, text
        /// A text for the case and a number for the end, kept in one row (``Deadline``).
        case textWithNumber
    }

    /// How a kind is written, kept and condensed (the rules behind `StoragePolicy`).
    public struct StorageRule: Sendable, Equatable {
        /// A new value is stored only when it moved by `absoluteChange` or the last one is older than `maxInterval`.
        public struct DeadBand: Sendable, Equatable {
            public let absoluteChange: Double
            public let maxInterval: Duration

            /// Whether `value` at `timestamp` is worth storing after the last stored one.
            public func shouldStore(_ value: Double, at timestamp: Date, lastStored: (value: Double, timestamp: Date)?) -> Bool {
                guard let lastStored else { return true }
                if timestamp.timeIntervalSince(lastStored.timestamp) >= maxInterval.timeInterval {
                    return true
                }
                return abs(value - lastStored.value) >= absoluteChange
            }
        }

        public let deadBand: DeadBand?
        /// Days a raw row is kept; `nil` keeps it forever.
        public let rawRetentionDays: Int?
        /// Whether the hourly rollup condenses old rows.
        public let hourlyRollup: Bool
        /// Values outside are sensor errors and are left out of the rollup.
        public let validRange: ClosedRange<Double>?

        /// Kept raw forever, no dead band, no rollup.
        static let keepRaw = StorageRule(deadBand: nil, rawRetentionDays: nil, hourlyRollup: false, validRange: nil)
    }

    /// What a value of the right shape must also satisfy to fit the kind.
    public enum Constraint: Sendable, Equatable {
        case none
        /// A number without a fraction.
        case wholeNumber
        /// A number that is the raw value of a ``HeatingMode``.
        case heatingMode
        /// A text of three numbers, "red green blue".
        case colorText
        /// A text ``Deadline`` can parse.
        case deadlineText
    }

    public let shape: Shape
    public let storage: StorageRule
    public let constraint: Constraint
    /// Whether the app may set a state of this kind through `PUT /entities/state` (the route still accepts only
    /// server-owned entities).
    public let isSettableFromApp: Bool
    /// The physical unit a number of this kind is stored in; `nil` for a kind without one (a switch, a mode, an index,
    /// a text). Fixed per kind: the stored number never carries its own unit.
    public let unit: Dimension?

    /// Whether `value` fits the kind: the right shape and its constraint.
    public func accepts(_ value: Value) -> Bool {
        switch (shape, value) {
        case (.bool, .bool):
            return true
        case (.number, .number(let number)):
            return accepts(number: number)
        case (.text, .text(let text)), (.textWithNumber, .text(let text)):
            return accepts(text: text)
        default:
            return false
        }
    }

    private func accepts(number: Double) -> Bool {
        switch constraint {
        case .wholeNumber:
            return Int(exactly: number) != nil
        case .heatingMode:
            return Int(exactly: number).flatMap(HeatingMode.init(rawValue:)) != nil
        default:
            return true
        }
    }

    private func accepts(text: String) -> Bool {
        switch constraint {
        case .colorText:
            return text.split(separator: " ").compactMap { Float($0) }.count == 3
        case .deadlineText:
            return Deadline(text: text) != nil
        default:
            return true
        }
    }

    private static let lightStorage = StorageRule(
        deadBand: nil,
        rawRetentionDays: 90,
        hourlyRollup: true,
        validRange: 0...100_000
    )

    private static let carbonDioxideStorage = StorageRule(
        deadBand: .init(absoluteChange: 25, maxInterval: .seconds(15 * 60)),
        rawRetentionDays: 90,
        hourlyRollup: true,
        validRange: 1...100_000
    )

    /// One percentage point is the battery's resolution; the 7 days only keep a flat level visibly alive.
    private static let batteryStorage = StorageRule(
        deadBand: .init(absoluteChange: 1, maxInterval: .seconds(7 * 24 * 3600)),
        rawRetentionDays: nil,
        hourlyRollup: false,
        validRange: nil
    )

    /// A cumulative meter reading: a reading below zero is an error. No dead band: the job reports a few readings an
    /// hour and every one counts for the consumption. The hourly rollup needs a retention, so raw rows go after 90 days.
    private static let meterReadingStorage = StorageRule(
        deadBand: nil,
        rawRetentionDays: 90,
        hourlyRollup: true,
        validRange: 0...Double.greatestFiniteMagnitude
    )

    private static func bool(isSettableFromApp: Bool = false) -> ValueDescriptor {
        ValueDescriptor(
            shape: .bool,
            storage: .keepRaw,
            constraint: .none,
            isSettableFromApp: isSettableFromApp,
            unit: nil
        )
    }

    private static func number(
        unit: Dimension?,
        storage: StorageRule = .keepRaw,
        constraint: Constraint = .none,
        isSettableFromApp: Bool = false
    ) -> ValueDescriptor {
        ValueDescriptor(
            shape: .number,
            storage: storage,
            constraint: constraint,
            isSettableFromApp: isSettableFromApp,
            unit: unit
        )
    }

    private static func structured(shape: Shape, constraint: Constraint) -> ValueDescriptor {
        ValueDescriptor(
            shape: shape,
            storage: .keepRaw,
            constraint: constraint,
            isSettableFromApp: false,
            unit: nil
        )
    }

    public static func descriptor(for type: CharacteristicsType) -> ValueDescriptor {
        switch type {
        case .motionSensor:
            return bool()
        case .contactSensor:
            return bool()
        case .switcher:
            return bool(isSettableFromApp: true)
        case .valve:
            return bool()
        case .lock:
            return bool()
        case .heating:
            return bool()
        case .lightSensor:
            return number(unit: UnitIlluminance.lux, storage: lightStorage)
        case .carbonDioxideSensorId:
            return number(unit: UnitDispersion.partsPerMillion, storage: carbonDioxideStorage, constraint: .wholeNumber)
        case .temperatureSensor:
            return number(unit: UnitTemperature.celsius)
        case .relativeHumiditySensor:
            return number(unit: UnitPercentage.percent)
        case .pmDensitySensor:
            return number(unit: UnitAirParticleDensity.microgramsPerCubicMeter)
        case .batterySensor:
            return number(unit: UnitPercentage.percent, storage: batteryStorage, constraint: .wholeNumber)
        case .brightness:
            return number(unit: UnitPercentage.percent, constraint: .wholeNumber)
        case .colorTemperature:
            return number(unit: nil)
        case .airQualitySensor:
            return number(unit: nil, constraint: .wholeNumber)
        case .targetTemperature:
            return number(unit: UnitTemperature.celsius, isSettableFromApp: true)
        case .heatingMode:
            return number(unit: nil, constraint: .heatingMode, isSettableFromApp: true)
        case .valvePosition:
            return number(unit: UnitPercentage.percent, constraint: .wholeNumber)
        case .temperatureCalibration:
            return number(unit: UnitTemperature.celsius)
        case .energyPrice:
            return number(unit: UnitEnergyPrice.eurosPerKilowattHour)
        case .heatingSetPoint, .hotWaterTemperature, .genericTemperature:
            return number(unit: UnitTemperature.celsius)
        case .waterPressure:
            return number(unit: UnitPressure.bars)
        case .gasMeterReading:
            return number(unit: UnitVolume.cubicMeters, storage: meterReadingStorage)
        case .electricityImportReading, .electricityExportReading:
            return number(unit: UnitEnergy.kilowattHours, storage: meterReadingStorage)
        case .energyDelivered:
            return number(unit: UnitEnergy.kilowattHours)
        case .genericState:
            return ValueDescriptor(shape: .text, storage: .keepRaw, constraint: .none, isSettableFromApp: false, unit: nil)
        case .deadline, .fireplaceQuestion:
            return structured(shape: .textWithNumber, constraint: .deadlineText)
        case .fireplaceState:
            return bool(isSettableFromApp: true)
        case .color:
            return structured(shape: .text, constraint: .colorText)
        }
    }
}
