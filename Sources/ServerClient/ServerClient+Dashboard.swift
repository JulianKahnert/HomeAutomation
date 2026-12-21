//
//  ServerClient+Dashboard.swift
//  ServerClient
//

import Foundation
import HAModels

/// The dashboard is built in the app over the server's generic reads: the directory with the current values
/// (`GET /properties`), the time zone (`GET /homes`) and the history of the few properties it charts (`POST /history/query`).
extension ServerClient {
    /// The dashboard of the home that owns the meters. What the server does not have is `nil` or empty; only a failed
    /// request throws.
    public func getEnergyDashboard(now: @escaping @Sendable () -> Date = { Date() }) async throws -> EnergyDashboard {
        async let allProperties = getProperties()
        async let homes = getHomes()
        let sources = EnergyDashboardSources(properties: try await allProperties)
        let timeZone = try await homes.first { $0.id == sources.home }.flatMap { TimeZone(identifier: $0.timeZone) } ?? HeatingRoomSources.defaultTimeZone
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        let now = now()
        let today = calendar.startOfDay(for: now)
        let weekStart = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        let thisYear = calendar.dateInterval(of: .year, for: now)?.start ?? today
        let monthsStart = calendar.date(byAdding: .year, value: -1, to: thisYear) ?? thisYear

        let meters = [sources.electricityImport, sources.gas].compactMap { $0?.key }
        async let monthsHistory = meterHistory(of: meters, start: monthsStart, end: now)
        let recentKeys = [sources.electricityImport, sources.price, sources.carState, sources.carEnergy, sources.solarEnergy].compactMap { $0?.key }
        let recent = recentKeys.isEmpty ? [:] : try await ServerHistoryReader(client: self).history(of: recentKeys, start: weekStart, end: now, includeOrigin: false)
        let months = try await monthsHistory

        func perMonth(_ property: PropertyInfo?) -> [ConsumptionBucket] {
            guard let property else { return [] }
            return MeterConsumption(readings: Self.readings(months[property.key] ?? [], until: now)).buckets(by: .month, from: monthsStart, through: now, calendar: calendar)
        }
        func deliveredToday(_ property: PropertyInfo?) -> Double? {
            guard let series = property.flatMap({ recent[$0.key] }) else { return nil }
            // The server stores no repeated value, so a day of zeros so far has a report and no entry.
            let isReportedToday = series.lastReport.map { $0 >= today } ?? false
            return DailyTotals.sum(series.entries.compactMap(Self.sample), on: now, calendar: calendar) ?? (isReportedToday ? 0 : nil)
        }

        var dashboard = EnergyDashboard(timeZone: timeZone)
        dashboard.outdoorTemperature = sources.outdoorTemperature(at: now)
        dashboard.heatPump = sources.heatPump
        dashboard.currentPrice = sources.currentPrice(at: now)
        dashboard.electricityMonths = perMonth(sources.electricityImport)
        dashboard.gasMonths = perMonth(sources.gas)
        dashboard.solarToday = deliveredToday(sources.solarEnergy)
        if let key = sources.electricityImport?.key {
            let consumption = MeterConsumption(readings: Self.readings([recent[key]].compactMap { $0 }, until: now))
            dashboard.electricityDays = consumption.buckets(by: .day, from: weekStart, through: now, calendar: calendar)
            dashboard.electricityToday = dashboard.electricityDays.last?.amount
            // A price that is no longer reported would silently price the rest of the day.
            if dashboard.currentPrice != nil, let price = sources.price {
                dashboard.costToday = consumption.cost(in: DateInterval(start: today, end: max(now, today)), prices: recent[price.key]?.all.compactMap(Self.sample) ?? [])
            }
        }
        if let car = sources.carState, case .text(let text)? = car.value, let state = CarChargingState(rawValue: text), let since = car.since {
            dashboard.car = EnergyDashboard.Car(state: state,
                                                since: since,
                                                energyToday: deliveredToday(sources.carEnergy),
                                                charges: CarChargingState.chargeIntervals(in: recent[car.key]?.all.map(EntityHistoryItem.init) ?? [], from: weekStart, to: now))
        }
        return dashboard
    }

    /// The readings of `meters` thinned out to one per six hours, enough for months: a series per request, oldest first, as a
    /// request takes 366 days at most.
    private func meterHistory(of meters: [PropertyKey], start: Date, end: Date) async throws -> [PropertyKey: [HeatingHistorySeries]] {
        guard !meters.isEmpty else { return [:] }
        let reader = ServerHistoryReader(client: self)
        let maximumRange: TimeInterval = 366 * 24 * 3_600
        let pieces = stride(from: start.timeIntervalSince1970, to: end.timeIntervalSince1970, by: maximumRange).map { Date(timeIntervalSince1970: $0) }
        let answers = try await withThrowingTaskGroup(of: (Int, [PropertyKey: HeatingHistorySeries]).self) { group in
            for (index, piece) in pieces.enumerated() {
                group.addTask {
                    (index, try await reader.history(of: meters, start: piece, end: min(piece.addingTimeInterval(maximumRange), end), includeOrigin: false, sampleSeconds: 21_600))
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return Dictionary(uniqueKeysWithValues: meters.map { meter in (meter, answers.compactMap { $0[meter] }) })
    }

    /// The readings of consecutive ranges as one series, so nothing is lost at a seam. A meter that stands still reports without
    /// a new entry, so its last reading holds until the last report.
    private static func readings(_ series: [HeatingHistorySeries], until now: Date) -> [(date: Date, value: Double)] {
        var readings = series.flatMap(\.all).compactMap(sample)
        if let newest = readings.max(by: { $0.date < $1.date }), let lastReport = series.last?.lastReport, min(lastReport, now) > newest.date {
            readings.append((min(lastReport, now), newest.value))
        }
        return readings
    }

    private static func sample(_ item: EntityStorageItem) -> (date: Date, value: Double)? {
        guard case .number(let number)? = item.value else { return nil }
        return (item.timestamp, number)
    }
}

/// Which property feeds which part of the dashboard.
struct EnergyDashboardSources {
    /// The home of the meters; `nil` without a meter.
    let home: HomeID?
    let electricityImport: PropertyInfo?
    let gas: PropertyInfo?
    let price: PropertyInfo?
    let carState: PropertyInfo?
    let carEnergy: PropertyInfo?
    let solarEnergy: PropertyInfo?
    /// The named temperatures by name, the hot water temperature and the water pressure.
    let heatPump: [EnergyDashboard.Measurement]
    private let outdoorTemperatures: [PropertyInfo]

    init(properties: [PropertyInfo]) {
        /// The unnamed property of a type, else the first by name.
        func main(_ type: CharacteristicsType, in properties: [PropertyInfo]) -> PropertyInfo? {
            properties.filter { $0.key.type == type && $0.key.owner.level == .home }
                .min { ($0.key.name ?? "", $0.key.owner.rawID.uuidString) < ($1.key.name ?? "", $1.key.owner.rawID.uuidString) }
        }
        let home = (main(.electricityImportReading, in: properties) ?? main(.gasMeterReading, in: properties))?.homeID
        let own = home.map { home in properties.filter { $0.homeID == home } } ?? properties
        func named(_ name: String, _ type: CharacteristicsType) -> PropertyInfo? {
            main(type, in: own.filter { $0.key.name == name })
        }
        self.home = home
        electricityImport = main(.electricityImportReading, in: own)
        gas = main(.gasMeterReading, in: own)
        price = main(.energyPrice, in: own)
        carState = named(EnergyMeasuringPoint.carCharging, .genericState)
        carEnergy = named(EnergyMeasuringPoint.carCharging, .energyDelivered)
        solarEnergy = named(EnergyMeasuringPoint.solarProduction, .energyDelivered)

        let byName = own.sorted { ($0.key.name ?? "", $0.key.owner.rawID.uuidString) < ($1.key.name ?? "", $1.key.owner.rawID.uuidString) }
        let temperatures = byName.filter { $0.key.type == .genericTemperature && $0.key.name != nil }
        func isOutdoor(_ property: PropertyInfo) -> Bool { property.key.name?.hasPrefix("Außentemperatur") ?? false }
        outdoorTemperatures = temperatures.filter(isOutdoor)
        heatPump = (temperatures.filter { !isOutdoor($0) } + byName.filter { $0.key.type == .hotWaterTemperature } + byName.filter { $0.key.type == .waterPressure })
            .compactMap { property in
                guard let value = property.number, let reported = property.lastReported else { return nil }
                return EnergyDashboard.Measurement(key: property.key, value: value, timestamp: reported)
            }
    }

    /// The last by name that reported within three hours: the heat pump's own sensor comes after the one of the cloud.
    func outdoorTemperature(at now: Date) -> Double? {
        outdoorTemperatures.last { $0.number != nil && $0.hasReported(within: 3 * 3_600, of: now) }?.number
    }

    /// `nil` once the price job is silent for an hour: the last price is not the one of the running slot any more.
    func currentPrice(at now: Date) -> Double? {
        guard let price, price.hasReported(within: 3_600, of: now) else { return nil }
        return price.number
    }
}

private extension PropertyInfo {
    var number: Double? {
        guard case .number(let number)? = value else { return nil }
        return number
    }

    /// The stored time of the last report is throttled, so a newer change counts through its own timestamp.
    var lastReported: Date? { [since, lastReport].compactMap { $0 }.max() }

    func hasReported(within age: TimeInterval, of now: Date) -> Bool {
        lastReported.map { now.timeIntervalSince($0) <= age } ?? false
    }
}
