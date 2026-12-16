//
//  CustomUnits.swift
//  HAModels
//

import Foundation

/// An electricity price in EUR per kWh. Foundation has no unit for it; the base unit is EUR/kWh.
public final class UnitEnergyPrice: Dimension, @unchecked Sendable {
    public static let eurosPerKilowattHour = UnitEnergyPrice(symbol: "€/kWh", converter: UnitConverterLinear(coefficient: 1))
    public static let centsPerKilowattHour = UnitEnergyPrice(symbol: "ct/kWh", converter: UnitConverterLinear(coefficient: 0.01))

    override public static func baseUnit() -> Self {
        // `Self` is always `UnitEnergyPrice`: the class is final.
        // swiftlint:disable:next force_cast
        eurosPerKilowattHour as! Self
    }
}

/// A share in percent (battery level, humidity, brightness, valve position). Foundation has no unit for it; the base unit is %.
public final class UnitPercentage: Dimension, @unchecked Sendable {
    public static let percent = UnitPercentage(symbol: "%", converter: UnitConverterLinear(coefficient: 1))

    override public static func baseUnit() -> Self {
        // swiftlint:disable:next force_cast
        percent as! Self
    }
}

/// The mass of particles per volume of air (fine dust). Foundation's `UnitConcentrationMass` has no such unit; the base unit is µg/m³.
public final class UnitAirParticleDensity: Dimension, @unchecked Sendable {
    public static let microgramsPerCubicMeter = UnitAirParticleDensity(symbol: "µg/m³", converter: UnitConverterLinear(coefficient: 1))

    override public static func baseUnit() -> Self {
        // swiftlint:disable:next force_cast
        microgramsPerCubicMeter as! Self
    }
}
