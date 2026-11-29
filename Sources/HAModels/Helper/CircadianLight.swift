//
//  CircadianLight.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 25.07.24.
//

// swiftlint:disable identifier_name

import Foundation
import Logging

private let log = Logger(label: "CircadianLight")

public func getNormalizedBrightnessValue(location: Location, sunData: SunData? = nil, current: Double? = nil) -> Float {
    guard let sunData = sunData ?? getSunData(location: location) else { return 0 }
    let current = current ?? Date().percentageOfDay(in: location.solarTimeZone())

    let adjustment = 0.1
    // A day shorter than the two fades leaves no full-brightness range.
    guard sunData.sunrise + adjustment <= sunData.sunset - adjustment else {
        log.warning("The day is too short for the circadian curve, using a medium brightness", metadata: ["sunrise": "\(sunData.sunrise)", "sunset": "\(sunData.sunset)"])
        return 0.5
    }

    let value: Double
    if (sunData.sunrise + adjustment...sunData.sunset - adjustment).contains(current) {
        value = 1
    } else if current < sunData.sunrise + adjustment {
        value = sin(1 / (sunData.sunrise + adjustment) * .pi * current - (0.5 * .pi)) / 2 + 0.5
    } else {

        let a = 1 / (1 - sunData.sunset + adjustment)
        value = cos(a * .pi * (current - sunData.sunset + adjustment)) / 2 + 0.5
    }

    return Float(value)
}

public func getNormalizedColorTemperatureValue(location: Location, sunData: SunData? = nil, current: Double? = nil) -> Float {
    guard let sunData = sunData ?? getSunData(location: location) else { return 0 }
    let current = current ?? Date().percentageOfDay(in: location.solarTimeZone())

    let steepness: Double = 1.3
    let x = steepness * (current - sunData.solarNoon + 0.5 / steepness)
    let value = -1 * cos(2 * .pi * x.clamped(to: 0...1)) / 2 + 0.5

    return Float(value)
}

public func getSunData(location: Location, for date: Date = Date(), serverTimeZone: TimeZone = .current) -> SunData? {
    guard let today = Sun.schedule(latitude: location.latitude, longitude: location.longitude, date: date),
          let sunrise = today.sunrise,
          let sunset = today.sunset else {
        assertionFailure("Could not get the sun data.")
        return nil
    }

    let timeZone = location.solarTimeZone(serverTimeZone: serverTimeZone, at: date)
    return SunData(sunrise: sunrise.date.percentageOfDay(in: timeZone),
                   sunset: sunset.date.percentageOfDay(in: timeZone),
                   solarNoon: today.solarNoon.date.percentageOfDay(in: timeZone),
                   solarMidnight: today.solarMidnight.date.percentageOfDay(in: timeZone))
}

extension Location {
    /// The sun's day starts and ends at about the same local time everywhere, unlike in the server's time zone.
    ///
    /// The server's own time zone is kept when its current offset is within 3 hours of the longitude-derived one,
    /// so a home near the server keeps its local clock (including daylight saving time).
    func solarTimeZone(serverTimeZone: TimeZone = .current, at date: Date = Date()) -> TimeZone {
        let longitudeSeconds = Int((longitude / 15).rounded()) * 3600
        if abs(serverTimeZone.secondsFromGMT(for: date) - longitudeSeconds) <= 3 * 3600 {
            return serverTimeZone
        }
        return TimeZone(secondsFromGMT: longitudeSeconds) ?? .gmt
    }
}

/// Data for the sun
///
/// All parameters are normalized to the current day with values between 0 and 1.
/// E.g. sunrise = 0.25 means that the sun rises at 6:00 am.
public struct SunData: Sendable {
    public init(sunrise: Double, sunset: Double, solarNoon: Double, solarMidnight: Double) {
        for value in [sunrise, sunset, solarNoon, solarMidnight] {
            assert((0...1).contains(value), "Wrong value for sun data: \(value)")
        }
        self.sunrise = sunrise.clamped(to: 0...1)
        self.sunset = sunset.clamped(to: 0...1)
        self.solarNoon = solarNoon.clamped(to: 0...1)
        self.solarMidnight = solarMidnight.clamped(to: 0...1)
    }

    public let sunrise: Double
    public let sunset: Double
    public let solarNoon: Double
    public let solarMidnight: Double
}
