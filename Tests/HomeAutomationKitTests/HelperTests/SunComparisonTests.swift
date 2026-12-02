//
//  SunComparisonTests.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 20.03.26.
//

import Foundation
@testable import HAModels
import Testing

struct SunComparisonTests {

    // Oldenburg, Germany
    private let latitude = 53.14194
    private let longitude = 8.21292
    private let timeZone = TimeZone(identifier: "Europe/Berlin").unwrapped

    private func date(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int = 0) throws -> Date {
        var calendar = Calendar.current
        calendar.timeZone = timeZone
        return try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)))
    }

    private func sunriseComponents(year: Int, month: Int, day: Int) throws -> (hour: Int, minute: Int) {
        var calendar = Calendar.current
        calendar.timeZone = timeZone
        let refDate = try date(year: year, month: month, day: day, hour: 12, minute: 0)
        let schedule = try #require(Sun.schedule(latitude: latitude, longitude: longitude, date: refDate, calendar: calendar, timeZone: timeZone))
        let sunrise = try #require(schedule.sunrise)
        return (calendar.component(.hour, from: sunrise.date), calendar.component(.minute, from: sunrise.date))
    }

    // MARK: - sunriseElevation

    @Test("Well before sunrise returns .below")
    func wellBeforeSunrise() throws {
        let testDate = try date(year: 2026, month: 3, day: 20, hour: 4, minute: 0)
        #expect(Sun.sunriseElevation(for: testDate, latitude: latitude, longitude: longitude, timeZone: timeZone) == .below)
    }

    @Test("One minute before sunrise returns .below")
    func oneMinuteBeforeSunrise() throws {
        let (sunriseHour, sunriseMinute) = try sunriseComponents(year: 2026, month: 3, day: 20)
        let testDate = try date(year: 2026, month: 3, day: 20, hour: sunriseHour, minute: sunriseMinute - 1)
        #expect(Sun.sunriseElevation(for: testDate, latitude: latitude, longitude: longitude, timeZone: timeZone) == .below)
    }

    @Test("Same minute as sunrise returns .horizon")
    func sameMinuteAsSunrise() throws {
        let (sunriseHour, sunriseMinute) = try sunriseComponents(year: 2026, month: 3, day: 20)
        let testDate = try date(year: 2026, month: 3, day: 20, hour: sunriseHour, minute: sunriseMinute)
        #expect(Sun.sunriseElevation(for: testDate, latitude: latitude, longitude: longitude, timeZone: timeZone) == .horizon)
    }

    @Test("One minute after sunrise returns .above")
    func oneMinuteAfterSunrise() throws {
        let (sunriseHour, sunriseMinute) = try sunriseComponents(year: 2026, month: 3, day: 20)
        let testDate = try date(year: 2026, month: 3, day: 20, hour: sunriseHour, minute: sunriseMinute + 1)
        #expect(Sun.sunriseElevation(for: testDate, latitude: latitude, longitude: longitude, timeZone: timeZone) == .above)
    }

    @Test("Well after sunrise returns .above")
    func wellAfterSunrise() throws {
        let testDate = try date(year: 2026, month: 3, day: 20, hour: 10, minute: 0)
        #expect(Sun.sunriseElevation(for: testDate, latitude: latitude, longitude: longitude, timeZone: timeZone) == .above)
    }

    // MARK: - Edge case: spring equinox (sunrise close to 06:30)

    @Test("Spring equinox: automation at sunrise+1min must not be .below")
    func springEquinoxEdgeCase() throws {
        let (sunriseHour, sunriseMinute) = try sunriseComponents(year: 2026, month: 3, day: 20)
        let automationDate = try date(year: 2026, month: 3, day: 20, hour: sunriseHour, minute: sunriseMinute + 1)
        let result = Sun.sunriseElevation(for: automationDate, latitude: latitude, longitude: longitude, timeZone: timeZone)
        #expect(result != .below, "Automation at \(sunriseHour):\(sunriseMinute + 1) must not trigger when sunrise is at \(sunriseHour):\(sunriseMinute)")
    }

    // MARK: - Seconds precision: both :00 and :59 of the same minute yield identical results

    @Test("Seconds within sunrise minute do not affect result")
    func secondsWithinSunriseMinute() throws {
        let (sunriseHour, sunriseMinute) = try sunriseComponents(year: 2026, month: 3, day: 20)
        let atSecond0 = try date(year: 2026, month: 3, day: 20, hour: sunriseHour, minute: sunriseMinute, second: 0)
        let atSecond15 = try date(year: 2026, month: 3, day: 20, hour: sunriseHour, minute: sunriseMinute, second: 15)
        let atSecond55 = try date(year: 2026, month: 3, day: 20, hour: sunriseHour, minute: sunriseMinute, second: 55)
        #expect(Sun.sunriseElevation(for: atSecond0, latitude: latitude, longitude: longitude, timeZone: timeZone) == .horizon)
        #expect(Sun.sunriseElevation(for: atSecond15, latitude: latitude, longitude: longitude, timeZone: timeZone) == .horizon)
        #expect(Sun.sunriseElevation(for: atSecond55, latitude: latitude, longitude: longitude, timeZone: timeZone) == .horizon)
    }

    @Test("Seconds at boundary: last second before sunrise minute is still .below")
    func secondsAtSunriseBoundary() throws {
        let (sunriseHour, sunriseMinute) = try sunriseComponents(year: 2026, month: 3, day: 20)
        let lastSecondBefore = try date(year: 2026, month: 3, day: 20, hour: sunriseHour, minute: sunriseMinute - 1, second: 55)
        #expect(Sun.sunriseElevation(for: lastSecondBefore, latitude: latitude, longitude: longitude, timeZone: timeZone) == .below)

        let firstSecondAfter = try date(year: 2026, month: 3, day: 20, hour: sunriseHour, minute: sunriseMinute + 1, second: 15)
        #expect(Sun.sunriseElevation(for: firstSecondAfter, latitude: latitude, longitude: longitude, timeZone: timeZone) == .above)
    }

    // MARK: - sunsetElevation

    @Test("Before sunset returns .above")
    func beforeSunset() throws {
        let testDate = try date(year: 2026, month: 3, day: 20, hour: 12, minute: 0)
        #expect(Sun.sunsetElevation(for: testDate, latitude: latitude, longitude: longitude, timeZone: timeZone) == .above)
    }

    @Test("After sunset returns .below")
    func afterSunset() throws {
        let testDate = try date(year: 2026, month: 3, day: 20, hour: 22, minute: 0)
        #expect(Sun.sunsetElevation(for: testDate, latitude: latitude, longitude: longitude, timeZone: timeZone) == .below)
    }

    // MARK: - isSunBelowHorizon

    private func sunsetComponents(year: Int, month: Int, day: Int) throws -> (hour: Int, minute: Int) {
        var calendar = Calendar.current
        calendar.timeZone = timeZone
        let refDate = try date(year: year, month: month, day: day, hour: 12, minute: 0)
        let schedule = try #require(Sun.schedule(latitude: latitude, longitude: longitude, date: refDate, calendar: calendar, timeZone: timeZone))
        let sunset = try #require(schedule.sunset)
        return (calendar.component(.hour, from: sunset.date), calendar.component(.minute, from: sunset.date))
    }

    @Test("After midnight, before sunrise returns true - the case a sunset-only check gets wrong")
    func afterMidnightBeforeSunriseIsBelowHorizon() throws {
        let testDate = try date(year: 2026, month: 3, day: 20, hour: 2, minute: 0)
        #expect(Sun.isSunBelowHorizon(for: testDate, latitude: latitude, longitude: longitude, timeZone: timeZone) == true)
    }

    @Test("One minute before sunrise returns true")
    func oneMinuteBeforeSunriseIsBelowHorizon() throws {
        let (hour, minute) = try sunriseComponents(year: 2026, month: 3, day: 20)
        let testDate = try date(year: 2026, month: 3, day: 20, hour: hour, minute: minute - 1)
        #expect(Sun.isSunBelowHorizon(for: testDate, latitude: latitude, longitude: longitude, timeZone: timeZone) == true)
    }

    @Test("One minute after sunrise returns false")
    func oneMinuteAfterSunriseIsBelowHorizon() throws {
        let (hour, minute) = try sunriseComponents(year: 2026, month: 3, day: 20)
        let testDate = try date(year: 2026, month: 3, day: 20, hour: hour, minute: minute + 1)
        #expect(Sun.isSunBelowHorizon(for: testDate, latitude: latitude, longitude: longitude, timeZone: timeZone) == false)
    }

    @Test("Noon returns false")
    func noonIsBelowHorizon() throws {
        let testDate = try date(year: 2026, month: 3, day: 20, hour: 12, minute: 0)
        #expect(Sun.isSunBelowHorizon(for: testDate, latitude: latitude, longitude: longitude, timeZone: timeZone) == false)
    }

    @Test("One minute after sunset returns true")
    func oneMinuteAfterSunsetIsBelowHorizon() throws {
        let (hour, minute) = try sunsetComponents(year: 2026, month: 3, day: 20)
        let testDate = try date(year: 2026, month: 3, day: 20, hour: hour, minute: minute + 1)
        #expect(Sun.isSunBelowHorizon(for: testDate, latitude: latitude, longitude: longitude, timeZone: timeZone) == true)
    }

    @Test("Late evening returns true")
    func lateEveningIsBelowHorizon() throws {
        let testDate = try date(year: 2026, month: 3, day: 20, hour: 23, minute: 30)
        #expect(Sun.isSunBelowHorizon(for: testDate, latitude: latitude, longitude: longitude, timeZone: timeZone) == true)
    }
}
