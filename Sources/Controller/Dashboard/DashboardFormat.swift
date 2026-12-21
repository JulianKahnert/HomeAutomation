//
//  DashboardFormat.swift
//  ControllerFeatures
//
//  Locale-aware texts of the Dashboard tab
//

import Foundation
import HAModels

enum DashboardFormat {
    /// "4.5 °C"
    static func celsius(_ value: Double, locale: Locale) -> String {
        "\(number(value, fractionDigits: 1, locale: locale)) °C"
    }

    /// "11.8 kWh"; whole numbers from 100 on.
    static func kilowattHours(_ value: Double, locale: Locale) -> String {
        "\(amount(value, locale: locale)) kWh"
    }

    /// The number of a consumption alone, for a chart that names its unit elsewhere.
    static func amount(_ value: Double, locale: Locale) -> String {
        number(value, fractionDigits: value < 100 ? 1 : 0, locale: locale)
    }

    static func euros(_ value: Double, locale: Locale) -> String {
        value.formatted(.currency(code: "EUR").locale(locale))
    }

    /// A price in EUR/kWh as "31.2 ct".
    static func cents(perKilowattHour price: Double, locale: Locale) -> String {
        "\(number(price * 100, fractionDigits: 1, locale: locale)) ct"
    }

    /// A heat pump value with the unit of its kind.
    static func value(_ measurement: EnergyDashboard.Measurement, locale: Locale) -> String {
        let type = measurement.key.type
        if ValueDescriptor.descriptor(for: type).unit is UnitTemperature {
            return celsius(measurement.value, locale: locale)
        }
        return EntityHistoryItem(timestamp: measurement.timestamp, valueKind: type.rawValue, value: .number(measurement.value))
            .localizedValueDescription(locale: locale)
    }

    /// "14:10", with day and month in front when it was not today.
    static func moment(_ date: Date, now: Date, timeZone: TimeZone, locale: Locale) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return HeatingFormat.time(date, includingDay: !calendar.isDate(date, inSameDayAs: now), calendar: calendar, locale: locale)
    }

    /// "Mon 14:10 – 16:40", or "Mon 14:10 – until now" for the charge that is still running.
    static func charge(_ interval: DateInterval, isRunning: Bool, timeZone: TimeZone, locale: Locale) -> String {
        let weekday = HeatingFormat.weekday(interval.start, timeZone: timeZone, locale: locale)
        let start = "\(weekday) \(HeatingFormat.time(interval.start, includingDay: false, timeZone: timeZone, locale: locale))"
        if isRunning { return String(localized: "\(start) – until now", bundle: .module) }
        return "\(start) – \(HeatingFormat.time(interval.end, includingDay: false, timeZone: timeZone, locale: locale))"
    }

    private static func number(_ value: Double, fractionDigits: Int, locale: Locale) -> String {
        value.formatted(.number.precision(.fractionLength(fractionDigits)).locale(locale))
    }
}

extension CarChargingState {
    var displayName: String {
        switch self {
        case .charging: return String(localized: "Charging", bundle: .module)
        case .connected: return String(localized: "Plugged in", bundle: .module)
        case .disconnected: return String(localized: "Not plugged in", bundle: .module)
        }
    }

    var symbolName: String {
        switch self {
        case .charging: return "bolt.car.fill"
        case .connected: return "powerplug.fill"
        case .disconnected: return "car"
        }
    }
}
