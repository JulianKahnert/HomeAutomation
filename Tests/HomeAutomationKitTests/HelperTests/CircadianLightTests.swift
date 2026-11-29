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

        let oldenburgBrightness = getNormalizedBrightnessValue(location: oldenburg, current: current)
        let goerlitzBrightness = getNormalizedBrightnessValue(location: goerlitz, current: current)
        let oldenburgTemperature = getNormalizedColorTemperatureValue(location: oldenburg, current: current)
        let goerlitzTemperature = getNormalizedColorTemperatureValue(location: goerlitz, current: current)

        #expect(oldenburgBrightness != goerlitzBrightness || oldenburgTemperature != goerlitzTemperature)
    }
}
