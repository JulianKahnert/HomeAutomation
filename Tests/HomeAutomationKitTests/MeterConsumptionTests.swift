//
//  MeterConsumptionTests.swift
//  HomeAutomationKitTests
//

import Foundation
import HAModels
import Testing

@Suite("Consumption from meter readings")
struct MeterConsumptionTests {
    private var berlin: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt
        return calendar
    }

    private func date(_ text: String) throws -> Date { try Date(text, strategy: .iso8601) }

    private func close(_ value: Double?, _ expected: Double) -> Bool { value.map { abs($0 - expected) < 1e-9 } ?? false }

    @Test("a day gets its share of the segments that cross midnight; the edges are partial and what lies outside is unknown")
    func interpolatesAcrossMidnight() throws {
        let consumption = MeterConsumption(readings: [
            (try date("2026-12-10T12:00:00+01:00"), 100),
            (try date("2026-12-11T12:00:00+01:00"), 124),
            (try date("2026-12-12T12:00:00+01:00"), 172)
        ])

        let days = consumption.buckets(by: .day, from: try date("2026-12-09T15:00:00+01:00"), through: try date("2026-12-13T00:00:00+01:00"), calendar: berlin)

        #expect(days.map(\.start) == (try ["09", "10", "11", "12", "13"].map { try date("2026-12-\($0)T00:00:00+01:00") }))
        #expect(days[0].amount == nil && days[4].amount == nil)
        #expect(close(days[1].amount, 12) && close(days[2].amount, 12 + 24) && close(days[3].amount, 24))
        #expect(days.map(\.isPartial) == [false, true, false, true, false])
    }

    @Test("a day of 23 or 25 hours is one day of the calendar", arguments: [("2026-03-29", 23.0), ("2026-10-25", 25.0)])
    func daylightSaving(day: String, hours: Double) throws {
        let noon = try date("\(day)T12:00:00Z")
        let readings = (-48...48).map { (date: noon.addingTimeInterval(Double($0) * 3_600), value: Double($0 + 100)) }   // 1 per hour

        let days = MeterConsumption(readings: readings).buckets(by: .day, from: noon, through: noon, calendar: berlin)

        #expect(days.count == 1)
        #expect(close(days[0].amount, hours))
        #expect(!days[0].isPartial)
    }

    @Test("months are calendar months and add up to the whole consumption")
    func months() throws {
        let start = try date("2026-01-01T00:00:00+01:00")
        let readings = (0...365).map { (date: start.addingTimeInterval(Double($0) * 86_400), value: Double($0) * 2) }

        let months = MeterConsumption(readings: readings).buckets(by: .month, from: start, through: try date("2026-12-31T12:00:00+01:00"), calendar: berlin)

        #expect(months.count == 12)
        #expect(close(months[1].amount, 56))
        #expect(close(months[0].amount, 62))
        #expect(close(months.compactMap(\.amount).reduce(0, +), 730))
        #expect(months.allSatisfy { !$0.isPartial })
    }

    @Test("a replaced meter starts again low: the falling segment counts nothing, the rest does")
    func replacedMeter() throws {
        let start = try date("2026-12-10T00:00:00+01:00")
        let readings = [(0.0, 41_730.0), (6, 41_736), (12, 11), (18, 15), (24, 16)].map { (date: start.addingTimeInterval($0.0 * 3_600), value: $0.1) }

        let day = MeterConsumption(readings: readings).buckets(by: .day, from: start, through: start, calendar: berlin)[0]

        #expect(close(day.amount, 6 + 0 + 4 + 1))
        #expect(!day.isPartial)
    }

    @Test("the order of the readings and duplicates of one instant do not change the result")
    func unsortedAndDuplicates() throws {
        let start = try date("2026-12-10T00:00:00+01:00")
        let readings = [(0.0, 10.0), (6, 12), (12, 18), (24, 20)].map { (date: start.addingTimeInterval($0.0 * 3_600), value: $0.1) }
        let messy = [readings[2], readings[0], (date: readings[1].date, value: 11), readings[3], readings[1], readings[2]]

        let expected = MeterConsumption(readings: readings).buckets(by: .day, from: start, through: start, calendar: berlin)

        #expect(MeterConsumption(readings: messy).buckets(by: .day, from: start, through: start, calendar: berlin) == expected)
        #expect(close(expected[0].amount, 10))
    }

    @Test("no reading or a single one measures nothing", arguments: [0, 1])
    func tooFewReadings(count: Int) throws {
        let start = try date("2026-12-10T00:00:00+01:00")
        let consumption = MeterConsumption(readings: Array([(date: start.addingTimeInterval(3_600), value: 5.0)].prefix(count)))

        #expect(consumption.buckets(by: .day, from: start, through: start, calendar: berlin) == [ConsumptionBucket(start: start, amount: nil)])
        #expect(consumption.cost(in: DateInterval(start: start, duration: 7_200), prices: [(start, 0.3)]) == nil)
    }

    // MARK: - cost

    private let midnight = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ hours: Double) -> Date { midnight.addingTimeInterval(hours * 3_600) }

    @Test("a segment that spans a price change is split at it; a price holds until the next one")
    func splitsAtPriceChanges() {
        let consumption = MeterConsumption(readings: [(at(-1), 0), (at(1), 2), (at(3), 6)])   // 1 per hour, then 2 per hour
        let prices: [(date: Date, value: Double)] = [(at(2), 0.5), (at(-5), 0.1), (at(0.5), 0.2)]

        let cost = consumption.cost(in: DateInterval(start: at(0), end: at(10)), prices: prices)

        #expect(close(cost, 0.5 * 0.1 + (0.5 + 2) * 0.2 + 2 * 0.5))
    }

    @Test("consumption before the first price has no cost; without consumption there it does not matter")
    func missingPrice() {
        let day = DateInterval(start: at(0), end: at(2))
        let consumption = MeterConsumption(readings: [(at(0), 0), (at(2), 2)])
        let late = MeterConsumption(readings: [(at(0), 5), (at(1), 5), (at(2), 6)])

        #expect(consumption.cost(in: day, prices: [(at(1), 0.2)]) == nil)
        #expect(consumption.cost(in: day, prices: []) == nil)
        #expect(close(late.cost(in: day, prices: [(at(1), 0.2)]), 0.2))
    }

    // MARK: - car and delivered energy

    private func state(_ text: String, _ hours: Double) -> EntityHistoryItem {
        EntityHistoryItem(timestamp: at(hours), valueKind: CharacteristicsType.genericState.rawValue, value: .text(text))
    }

    @Test("charges begin at the range for one from before it and end now for a running one; an unknown state ends one")
    func chargeIntervals() {
        let items = [state("charging", 9), state("connected", 8), state("charging", 6), state("someNewState", 7), state("disconnected", 2), state("charging", -3)]

        let charges = CarChargingState.chargeIntervals(in: items, from: at(0), to: at(10))

        #expect(charges == [DateInterval(start: at(0), end: at(2)), DateInterval(start: at(6), end: at(7)), DateInterval(start: at(9), end: at(10))])
    }

    @Test("the sum of a day takes the periods that start on it, across a day of 25 hours; no value is not zero")
    func daySum() throws {
        let day = try date("2026-10-25T12:00:00+01:00")
        let amounts: [(date: Date, value: Double)] = [
            (try date("2026-10-24T23:45:00+02:00"), 100), (try date("2026-10-25T00:00:00+02:00"), 1),
            (try date("2026-10-25T23:45:00+01:00"), 2), (try date("2026-10-26T00:00:00+01:00"), 100)
        ]
        #expect(DailyTotals.sum(amounts, on: day, calendar: berlin) == 3)
        #expect(DailyTotals.sum(amounts, on: day.addingTimeInterval(-10 * 86_400), calendar: berlin) == nil)
    }
}
