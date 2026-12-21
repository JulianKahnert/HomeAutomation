//
//  DashboardPresentationTests.swift
//  ControllerTests
//
//  The pure rules of the Dashboard tab: months against the previous year, texts, columns and the condition lines
//

@testable import Controller
import Foundation
import HAModels
import ServerClient
import Testing

@Suite("Dashboard presentation")
struct DashboardPresentationTests {
    private let berlin = HeatingRoomSources.defaultTimeZone
    private let german = Locale(identifier: "de_DE")
    private let english = Locale(identifier: "en_US")

    private func date(_ year: Int, _ month: Int, _ day: Int = 1, _ hour: Int = 0, _ minute: Int = 0) throws -> Date {
        try #require(HeatingPreviewData.calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
    }

    // MARK: Months

    @Test("the months of the newest year stand next to those of the year before")
    func yearComparison() throws {
        let buckets = [
            ConsumptionBucket(start: try date(2025, 1), amount: 310, isPartial: true),
            ConsumptionBucket(start: try date(2025, 3), amount: 295),
            ConsumptionBucket(start: try date(2026, 1), amount: 520),
            ConsumptionBucket(start: try date(2026, 2), amount: nil),
            ConsumptionBucket(start: try date(2026, 3), amount: 0, isPartial: true)
        ]
        let comparison = try #require(YearComparison(buckets, timeZone: berlin, locale: german))

        #expect(comparison.year == 2026)
        #expect(comparison.bars.count == 12)
        #expect(comparison.bars.map(\.axisLabel).prefix(3) == ["J", "F", "M"])
        #expect(comparison.bars[0] == ConsumptionBar(id: "1", axisLabel: "J", name: "Januar", amount: 520, previousAmount: 310, isPreviousPartial: true))
        #expect(comparison.bars[1].amount == nil)
        #expect(comparison.bars[1].previousAmount == nil)
        #expect(comparison.bars[2] == ConsumptionBar(id: "3", axisLabel: "M", name: "März", amount: 0, isPartial: true, previousAmount: 295))
        #expect(comparison.bars[11].amount == nil)
        #expect(comparison.runningMonth == "März")
    }

    @Test("a month belongs to the home's time zone, not to the device's")
    func monthsFollowTheHome() throws {
        // 1 January 2026 in Berlin is still December 2025 in UTC.
        let newYear = ConsumptionBucket(start: try date(2026, 1), amount: 5)

        #expect(YearComparison([newYear], timeZone: berlin, locale: german)?.year == 2026)
        #expect(YearComparison([newYear], timeZone: .gmt, locale: german)?.year == 2025)
    }

    @Test("without buckets there is nothing to compare")
    func noBuckets() {
        #expect(YearComparison([], timeZone: berlin, locale: german) == nil)
    }

    @Test("the legend names the years without a thousands separator, and the running month only while it runs")
    func legend() throws {
        let complete = try #require(YearComparison([ConsumptionBucket(start: try date(2026, 12), amount: 5)], timeZone: berlin, locale: english))
        let running = try #require(YearComparison([ConsumptionBucket(start: try date(2026, 12), amount: 5, isPartial: true)], timeZone: berlin, locale: english))
        let empty = try #require(YearComparison([ConsumptionBucket(start: try date(2026, 12), amount: nil, isPartial: true)], timeZone: berlin, locale: english))

        #expect(complete.legend == "Bars 2026, lines 2025.")
        #expect(running.legend == "Bars 2026, lines 2025. December is still running.")
        #expect(empty.runningMonth == nil)
    }

    // MARK: Days

    @Test("the days carry their weekday and the average leaves out today and days without a reading")
    func days() throws {
        let buckets = [
            ConsumptionBucket(start: try date(2026, 12, 19), amount: 10),
            ConsumptionBucket(start: try date(2026, 12, 20), amount: nil),
            ConsumptionBucket(start: try date(2026, 12, 21), amount: 20),
            ConsumptionBucket(start: try date(2026, 12, 22), amount: 1, isPartial: true)
        ]
        let bars = ConsumptionBar.days(buckets, timeZone: berlin, locale: german)

        #expect(bars.map(\.axisLabel) == ["Sa.", "So.", "Mo.", "Di."])
        #expect(bars.map(\.name) == ["Samstag", "Sonntag", "Montag", "Dienstag"])
        #expect(Set(bars.map(\.id)).count == 4)
        #expect(ConsumptionBar.averagePerDay(buckets) == 15)
        #expect(ConsumptionBar.averagePerDay([buckets[1], buckets[3]]) == nil)
    }

    // MARK: Texts

    @Test("numbers follow the locale")
    func numbers() {
        #expect(DashboardFormat.celsius(4.5, locale: german) == "4,5 °C")
        #expect(DashboardFormat.kilowattHours(11.84, locale: german) == "11,8 kWh")
        #expect(DashboardFormat.kilowattHours(99.9, locale: english) == "99.9 kWh")
        #expect(DashboardFormat.kilowattHours(412.6, locale: english) == "413 kWh")
        #expect(DashboardFormat.cents(perKilowattHour: 0.3125, locale: english) == "31.2 ct")
        #expect(DashboardFormat.euros(3.42, locale: english) == "€3.42")
    }

    @Test("a heat pump value carries the unit of its kind")
    func heatPumpValues() {
        let home = HomeID(UUID())
        func text(_ type: CharacteristicsType, _ value: Double) -> String {
            DashboardFormat.value(.init(key: PropertyKey(home: home, type: type), value: value, timestamp: Date()), locale: german)
        }

        #expect(text(.genericTemperature, 38) == "38,0 °C")
        #expect(text(.hotWaterTemperature, 48.25) == "48,2 °C")
        #expect(text(.waterPressure, 1.6) == "1,60 bar")
    }

    @Test("a moment names the day only when it was not today")
    func moments() throws {
        let now = try date(2026, 12, 21, 13, 43)

        #expect(DashboardFormat.moment(try date(2026, 12, 21, 0, 5), now: now, timeZone: berlin, locale: german) == "00:05")
        #expect(DashboardFormat.moment(try date(2026, 12, 20, 23, 55), now: now, timeZone: berlin, locale: german) == "20.12. 23:55")
    }

    @Test("a charge names its day and its times; a running one is open")
    func charges() throws {
        let charge = DateInterval(start: try date(2026, 12, 21, 14, 10), end: try date(2026, 12, 21, 16, 40))

        #expect(DashboardFormat.charge(charge, isRunning: false, timeZone: berlin, locale: german) == "Mo. 14:10 – 16:40")
        #expect(DashboardFormat.charge(charge, isRunning: true, timeZone: berlin, locale: german) == "Mo. 14:10 – until now")
    }

    // MARK: Layout

    @Test("the car, solar and fireplace tiles appear only when the home has them")
    func optionalTiles() {
        let car = EnergyDashboard.Car(state: .connected, since: Date(), energyToday: nil, charges: [])
        let optional: [DashboardTileKind] = [.fireplace, .car, .solar]

        #expect(DashboardLayout.tiles(energy: nil, hasFireplace: false) == DashboardTileKind.allCases.filter { !optional.contains($0) })
        #expect(DashboardLayout.tiles(energy: EnergyDashboard(solarToday: 0, car: car), hasFireplace: true) == DashboardTileKind.allCases)
    }

    @Test("the columns follow the width; accessibility sizes keep one", arguments: [(0.0, 1), (402, 1), (699, 1), (700, 2), (1_099, 2), (1_100, 3)])
    func columnCount(width: Double, count: Int) {
        #expect(DashboardLayout.columnCount(width: width, isAccessibilitySize: false) == count)
        #expect(DashboardLayout.columnCount(width: width, isAccessibilitySize: true) == 1)
    }

    @Test("every tile lands in exactly one column, the first ones on top")
    func columns() {
        let tiles = DashboardTileKind.allCases
        let columns = DashboardLayout.columns(tiles, count: 3)

        #expect(columns.map(\.first) == [tiles[0], tiles[1], tiles[2]])
        #expect(columns.reduce(0) { $0 + $1.count } == tiles.count)
        #expect(DashboardLayout.columns(tiles, count: 1) == [tiles])
    }

    // MARK: Condition

    private func device(_ level: Int) -> DeviceListItem {
        DeviceListItem(id: UUID(),
                       name: "Eve Motion",
                       category: "Sensor",
                       homeId: UUID(),
                       homeName: "Zuhause",
                       roomId: nil,
                       roomName: "Flur",
                       hasBattery: true,
                       batteryLevel: level,
                       isReachable: true,
                       lastSeen: nil)
    }

    private func texts(status: ServerStatus?, isUnreachable: Bool = false, config: ConfigState? = nil, devices: [DeviceListItem] = []) -> [String] {
        DashboardCondition.lines(status: status, isUnreachable: isUnreachable, incompleteConfig: config, devices: devices, batteryThreshold: 30).map(\.text)
    }

    @Test("a healthy home has one line for the adapter, one for the jobs and one for the batteries")
    func healthy() {
        let jobs = [JobStatus(name: "a", displayName: "A", cadenceMinutes: 1, state: .ok), JobStatus(name: "b", displayName: "B", cadenceMinutes: 1, state: .neverRun)]
        let status = ServerStatus(adapter: .init(state: "connected"), jobs: jobs)

        #expect(texts(status: status, devices: [device(80)]) == ["Adapter connected", "All jobs OK", "All batteries are fine"])
    }

    @Test("every problem has its own line, and an unreachable server keeps the last known ones")
    func problems() {
        let jobs = [JobStatus(name: "gas", displayName: "Gaszähler", cadenceMinutes: 1, state: .degraded), JobStatus(name: "b", displayName: "B", cadenceMinutes: 1, state: .ok)]
        let status = ServerStatus(adapter: .init(state: "connecting"), jobs: jobs)
        let config = ConfigState(isComplete: false, skippedAutomations: 2)

        #expect(texts(status: status, isUnreachable: true, config: config, devices: [device(10), device(80)]) == [
            "Server unreachable",
            "Adapter disconnected",
            "Gaszähler",
            "Configuration incomplete: 2 automations not running",
            "1 battery weak"
        ])
        #expect(texts(status: nil, devices: [device(10), device(20)]) == ["2 batteries weak"])
        #expect(texts(status: nil).isEmpty)
    }
}
