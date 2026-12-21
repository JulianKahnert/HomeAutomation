//
//  MeterConsumption.swift
//  HAModels
//

import Foundation

/// The consumption a cumulative meter measured, from its readings: linear between two readings, 0 across a falling one
/// (the meter was replaced), unknown before the first reading and after the last.
public struct MeterConsumption: Sendable {
    /// What was consumed since the first reading, at the time of each reading, oldest first.
    private let totals: [(date: Date, amount: Double)]

    /// - Parameter readings: In any order; of several readings of one instant the highest counts.
    public init(readings: [(date: Date, value: Double)]) {
        var totals: [(date: Date, amount: Double)] = []
        var amount = 0.0
        var lastValue: Double?
        for (date, value) in Dictionary(readings.map { ($0.date, $0.value) }, uniquingKeysWith: max).sorted(by: { $0.key < $1.key }) {
            amount += max(value - (lastValue ?? value), 0)
            totals.append((date, amount))
            lastValue = value
        }
        self.totals = totals
    }

    /// The consumption per calendar period (`.day` or `.month`), from the period of `start` to the one of `end`.
    public func buckets(by component: Calendar.Component, from start: Date, through end: Date, calendar: Calendar) -> [ConsumptionBucket] {
        var buckets: [ConsumptionBucket] = []
        var date = start
        while date <= end, let period = calendar.dateInterval(of: component, for: date), period.end > date {
            if let covered = covered(of: period) {
                buckets.append(ConsumptionBucket(start: period.start, amount: amount(in: covered), isPartial: covered != period))
            } else {
                buckets.append(ConsumptionBucket(start: period.start, amount: nil))
            }
            date = period.end
        }
        return buckets
    }

    /// What the consumption in `interval` cost, each stretch at its price of the time.
    /// - Parameter prices: The price per unit from its date until the next one, in any order.
    /// - Returns: `nil` when no reading covers the interval or consumption lies before the first price.
    public func cost(in interval: DateInterval, prices: [(date: Date, value: Double)]) -> Double? {
        guard let covered = covered(of: interval) else { return nil }
        let sorted = prices.sorted { $0.date < $1.date }
        let unpricedEnd = min(max(sorted.first?.date ?? covered.end, covered.start), covered.end)
        guard amount(in: DateInterval(start: covered.start, end: unpricedEnd)) == 0 else { return nil }
        var cost = 0.0
        for (index, price) in sorted.enumerated() {
            let from = max(price.date, covered.start)
            let until = min(index + 1 < sorted.count ? sorted[index + 1].date : covered.end, covered.end)
            guard from < until else { continue }
            cost += amount(in: DateInterval(start: from, end: until)) * price.value
        }
        return cost
    }

    /// The part of `interval` between the first and the last reading; `nil` when there is none.
    private func covered(of interval: DateInterval) -> DateInterval? {
        guard let first = totals.first?.date, let last = totals.last?.date else { return nil }
        let start = max(interval.start, first)
        let end = min(interval.end, last)
        guard start < end else { return nil }
        return DateInterval(start: start, end: end)
    }

    private func amount(in covered: DateInterval) -> Double {
        total(at: covered.end) - total(at: covered.start)
    }

    private func total(at date: Date) -> Double {
        // Binary search for the first reading at or after `date`: a dashboard asks per price slot over thousands of readings.
        var low = 0
        var high = totals.count
        while low < high {
            let middle = (low + high) / 2
            if totals[middle].date < date { low = middle + 1 } else { high = middle }
        }
        guard low < totals.count else { return totals.last?.amount ?? 0 }
        let next = totals[low]
        guard low > 0, next.date > date else { return next.amount }
        let previous = totals[low - 1]
        let share = date.timeIntervalSince(previous.date) / next.date.timeIntervalSince(previous.date)
        return previous.amount + (next.amount - previous.amount) * share
    }
}
