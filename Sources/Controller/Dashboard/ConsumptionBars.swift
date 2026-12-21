//
//  ConsumptionBars.swift
//  ControllerFeatures
//
//  The consumption buckets as the bars of a dashboard chart: the last days, and this year against the last one
//

import Foundation
import HAModels

/// One bar of a consumption chart, with the value of the previous year as an optional mark.
struct ConsumptionBar: Equatable, Identifiable {
    /// The chart category: unique per bar, unlike `axisLabel` ("J" is January, June and July).
    let id: String
    let axisLabel: String
    /// The full name of the period for VoiceOver.
    let name: String
    /// `nil` leaves the place of the bar empty.
    var amount: Double?
    var isPartial = false
    var previousAmount: Double?
    var isPreviousPartial = false

    /// One bar per day, named after its weekday.
    static func days(_ buckets: [ConsumptionBucket], timeZone: TimeZone, locale: Locale) -> [ConsumptionBar] {
        buckets.map { bucket in
            let style = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, calendar: Calendar(identifier: .gregorian), timeZone: timeZone)
            return ConsumptionBar(id: String(Int(bucket.start.timeIntervalSince1970)),
                                  axisLabel: HeatingFormat.weekday(bucket.start, timeZone: timeZone, locale: locale),
                                  name: bucket.start.formatted(style.weekday(.wide)),
                                  amount: bucket.amount,
                                  isPartial: bucket.isPartial)
        }
    }

    /// The mean of the days the readings cover completely; today is still running and would pull it down.
    static func averagePerDay(_ buckets: [ConsumptionBucket]) -> Double? {
        let amounts = buckets.filter { !$0.isPartial }.compactMap(\.amount)
        guard !amounts.isEmpty else { return nil }
        return amounts.reduce(0, +) / Double(amounts.count)
    }
}

/// The twelve months of the newest year, each with the same month of the year before.
struct YearComparison: Equatable {
    let year: Int
    let bars: [ConsumptionBar]
    /// The name of the newest month while its readings are not complete.
    let runningMonth: String?

    /// `nil` without a single bucket.
    init?(_ buckets: [ConsumptionBucket], timeZone: TimeZone, locale: Locale) {
        guard let newest = buckets.max(by: { $0.start < $1.start }) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.locale = locale
        /// Months since year 0, so the previous year is twelve less.
        func monthIndex(_ date: Date) -> Int {
            calendar.component(.year, from: date) * 12 + calendar.component(.month, from: date) - 1
        }

        let byMonth = Dictionary(buckets.map { (monthIndex($0.start), $0) }, uniquingKeysWith: { _, last in last })
        let year = calendar.component(.year, from: newest.start)
        let names = calendar.standaloneMonthSymbols
        let labels = calendar.veryShortStandaloneMonthSymbols
        self.year = year
        runningMonth = newest.isPartial && newest.amount != nil ? names[monthIndex(newest.start) % 12] : nil
        bars = (0..<12).map { month in
            let current = byMonth[year * 12 + month]
            let previous = byMonth[(year - 1) * 12 + month]
            return ConsumptionBar(id: String(month + 1),
                                  axisLabel: labels[month],
                                  name: names[month],
                                  amount: current?.amount,
                                  isPartial: current?.isPartial ?? false,
                                  previousAmount: previous?.amount,
                                  isPreviousPartial: previous?.isPartial ?? false)
        }
    }

    /// "Bars 2026, lines 2025. December is still running."
    var legend: String {
        // The years go in as text: a number would get a thousands separator.
        let years = (String(year), String(year - 1))
        guard let runningMonth else { return String(localized: "Bars \(years.0), lines \(years.1).", bundle: .module) }
        return String(localized: "Bars \(years.0), lines \(years.1). \(runningMonth) is still running.", bundle: .module)
    }
}
