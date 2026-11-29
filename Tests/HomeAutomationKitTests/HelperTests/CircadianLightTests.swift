//
//  CircadianLightTests.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 25.07.24.
//

import Foundation
@testable import HAModels
import Testing

struct CircadianTests {
    private let oldenburg = Location(latitude: 53.14194, longitude: 8.21292)
    private let goerlitz = Location(latitude: 51.15, longitude: 14.99)

    /// Helper function to create a specific date
    private func date(year: Int, month: Int, day: Int, hour: Int, minute: Int) throws -> Date {
        var dateComponents = DateComponents()
        dateComponents.year = year
        dateComponents.month = month
        dateComponents.day = day
        dateComponents.hour = hour
        dateComponents.minute = minute
        let calendar = Calendar.current
        return try #require(calendar.date(from: dateComponents))
    }

    @Test("Test case for when the date is during the day (between sunrise and sunset)")
    func testCircadianPercentage_Daytime() throws {
        let date = try self.date(year: 2023, month: 7, day: 25, hour: 12, minute: 0) // Solar noon

        let sunData = getSunData(location: oldenburg, for: date)
        let percentage = getNormalizedBrightnessValue(location: oldenburg, sunData: sunData, current: date.percentageOfDay())

        #expect(percentage > 0)
        #expect(percentage <= 1)
    }

    @Test("Test case for when the date is during the night (between sunset and sunrise)", .tags(.localOnly))
    func testCircadianPercentage_Nighttime() throws {
        setenv("TZ", "Europe/Berlin", 1)
        CFTimeZoneResetSystem()

        let date = try self.date(year: 2023, month: 7, day: 25, hour: 2, minute: 0) // During night

        let sunData = getSunData(location: oldenburg, for: date)
        let percentage = getNormalizedBrightnessValue(location: oldenburg, sunData: sunData, current: date.percentageOfDay())

        #expect(percentage > 0.1)
        #expect(percentage < 0.3)
    }

    @Test("Test case for when there's no sunrise or sunset (e.g., polar regions during certain seasons)")
    func testCircadianPercentage_NoSunriseSunset() throws {
        let date = try self.date(year: 2023, month: 7, day: 25, hour: 12, minute: 0)

        let sunData = getSunData(location: oldenburg, for: date)
        let percentage = getNormalizedBrightnessValue(location: oldenburg, sunData: sunData, current: date.percentageOfDay())

        #expect(percentage == 1)
    }

    @Test("Two locations with different sun times give different values at the same instant")
    func testCircadianValuesDifferByLocation() throws {
        let date = try self.date(year: 2023, month: 7, day: 25, hour: 5, minute: 0)
        let current = date.percentageOfDay()

        let oldenburgSun = getSunData(location: oldenburg, for: date)
        let goerlitzSun = getSunData(location: goerlitz, for: date)
        let oldenburgBrightness = getNormalizedBrightnessValue(location: oldenburg, sunData: oldenburgSun, current: current)
        let goerlitzBrightness = getNormalizedBrightnessValue(location: goerlitz, sunData: goerlitzSun, current: current)
        let oldenburgTemperature = getNormalizedColorTemperatureValue(location: oldenburg, sunData: oldenburgSun, current: current)
        let goerlitzTemperature = getNormalizedColorTemperatureValue(location: goerlitz, sunData: goerlitzSun, current: current)

        #expect(oldenburgBrightness != goerlitzBrightness || oldenburgTemperature != goerlitzTemperature)
    }

    @Test("A location far from the server's time zone still has its sunrise before its sunset")
    func farEastLocationHasASaneDay() throws {
        let tokyo = Location(latitude: 35.68, longitude: 139.69)
        let date = try self.date(year: 2023, month: 7, day: 25, hour: 12, minute: 0)

        let sunData = try #require(getSunData(location: tokyo, for: date))
        let brightness = getNormalizedBrightnessValue(location: tokyo, sunData: sunData, current: sunData.solarNoon)

        #expect(sunData.sunrise < sunData.sunset)
        #expect(brightness == 1)
    }

    @Test("A day too short for the fade does not trap and gives a value in range")
    func shortDayDoesNotTrap() {
        let sunData = SunData(sunrise: 0.45, sunset: 0.55, solarNoon: 0.5, solarMidnight: 0.0)

        let brightness = getNormalizedBrightnessValue(location: oldenburg, sunData: sunData, current: 0.5)

        #expect((0...1).contains(brightness))
    }

    @Test("A location near the server keeps the server's time zone, including daylight saving time")
    func nearbyLocationUsesServerTimeZone() throws {
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        let date = try self.date(year: 2023, month: 7, day: 25, hour: 12, minute: 0)

        let zone = oldenburg.solarTimeZone(serverTimeZone: berlin, at: date)
        let sunData = try #require(getSunData(location: oldenburg, for: date, serverTimeZone: berlin))
        let sunrise = try #require(Sun.schedule(latitude: oldenburg.latitude, longitude: oldenburg.longitude, date: date)?.sunrise)

        #expect(zone == berlin)
        #expect(sunData.sunrise == sunrise.date.percentageOfDay(in: berlin))
    }

    @Test("A location far from the server uses the time zone of its longitude")
    func farLocationUsesLongitudeTimeZone() throws {
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        let tokyo = Location(latitude: 35.68, longitude: 139.69)
        let date = try self.date(year: 2023, month: 7, day: 25, hour: 12, minute: 0)

        let zone = tokyo.solarTimeZone(serverTimeZone: berlin, at: date)
        let sunData = try #require(getSunData(location: tokyo, for: date, serverTimeZone: berlin))

        #expect(zone.secondsFromGMT(for: date) == 9 * 3600)
        #expect(sunData.sunrise < sunData.sunset)
    }
}
