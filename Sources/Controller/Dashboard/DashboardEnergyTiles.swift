//
//  DashboardEnergyTiles.swift
//  ControllerFeatures
//
//  The tiles of the energy part: outdoor temperature, electricity, gas, heat pump, car and solar panels
//

import HAModels
import SwiftUI

/// The one big number of a tile.
private struct DashboardFigure: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.largeTitle.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(color)
    }
}

struct OutdoorTemperatureTile: View {
    let energy: EnergyDashboard?
    let isOutdated: Bool
    @Environment(\.locale) private var locale

    var body: some View {
        DashboardTile(title: String(localized: "Outdoors", bundle: .module), isOutdated: isOutdated) {
            if let temperature = energy?.outdoorTemperature {
                DashboardFigure(text: DashboardFormat.celsius(temperature, locale: locale), color: .blue)
            } else {
                DashboardNoValue(isLoading: energy == nil && !isOutdated)
            }
        }
    }
}

struct ElectricityTodayTile: View {
    let energy: EnergyDashboard?
    let isOutdated: Bool
    @Environment(\.locale) private var locale

    var body: some View {
        DashboardTile(title: String(localized: "Electricity today", bundle: .module), detail: price, isOutdated: isOutdated) {
            if let amount = energy?.electricityToday {
                let amountText = DashboardFormat.kilowattHours(amount, locale: locale)
                if let cost = energy?.costToday {
                    VStack(alignment: .leading, spacing: 2) {
                        DashboardFigure(text: DashboardFormat.euros(cost, locale: locale), color: .orange)
                        Text("\(amountText) from the grid, without base fee", bundle: .module)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    DashboardFigure(text: amountText, color: .orange)
                }
            } else {
                DashboardNoValue(isLoading: energy == nil && !isOutdated)
            }
        }
    }

    private var price: String? {
        energy?.currentPrice.map { String(localized: "now \(DashboardFormat.cents(perKilowattHour: $0, locale: locale))", bundle: .module) }
    }
}

struct ElectricityDaysTile: View {
    let energy: EnergyDashboard?
    let isOutdated: Bool
    @Environment(\.locale) private var locale

    var body: some View {
        DashboardTile(title: String(localized: "Electricity, last 7 days", bundle: .module), detail: average, isOutdated: isOutdated) {
            if let energy, energy.electricityDays.contains(where: { $0.amount != nil }) {
                ConsumptionChart(bars: ConsumptionBar.days(energy.electricityDays, timeZone: energy.timeZone, locale: locale), unit: "kWh", color: .orange)
            } else {
                DashboardNoValue(isLoading: energy == nil && !isOutdated)
            }
        }
    }

    private var average: String? {
        energy.flatMap { ConsumptionBar.averagePerDay($0.electricityDays) }
            .map { "Ø \(DashboardFormat.kilowattHours($0, locale: locale))" }
    }
}

/// The consumption per month of one meter, this year against the last one.
struct MonthsTile: View {
    let title: String
    let unit: String
    let color: Color
    /// `nil` before the first answer.
    let buckets: [ConsumptionBucket]?
    let timeZone: TimeZone?
    let isOutdated: Bool
    @Environment(\.locale) private var locale

    var body: some View {
        DashboardTile(title: title, detail: unit, isOutdated: isOutdated) {
            if let comparison {
                ConsumptionChart(bars: comparison.bars, unit: unit, color: color)
                Text(comparison.legend)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                DashboardNoValue(isLoading: buckets == nil && !isOutdated)
            }
        }
    }

    private var comparison: YearComparison? {
        guard let buckets, let timeZone, buckets.contains(where: { $0.amount != nil }) else { return nil }
        return YearComparison(buckets, timeZone: timeZone, locale: locale)
    }
}

struct HeatPumpTile: View {
    /// `nil` before the first answer.
    let measurements: [EnergyDashboard.Measurement]?
    let isOutdated: Bool
    @Environment(\.locale) private var locale

    var body: some View {
        DashboardTile(title: String(localized: "Heat pump", bundle: .module), isOutdated: isOutdated) {
            if let measurements, !measurements.isEmpty {
                ForEach(measurements) { measurement in
                    DashboardRow(name: measurement.name ?? measurement.key.type.displayName,
                                 value: DashboardFormat.value(measurement, locale: locale))
                }
            } else {
                DashboardNoValue(isLoading: measurements == nil && !isOutdated)
            }
        }
    }
}

struct CarTile: View {
    let car: EnergyDashboard.Car
    let timeZone: TimeZone
    let isOutdated: Bool
    @Environment(\.locale) private var locale

    var body: some View {
        DashboardTile(title: String(localized: "Car", bundle: .module), isOutdated: isOutdated) {
            VStack(alignment: .leading, spacing: 2) {
                Label(car.state.displayName, systemImage: car.state.symbolName)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(car.state == .charging ? Color.green : Color.primary)
                Text("since \(DashboardFormat.moment(car.since, now: Date(), timeZone: timeZone, locale: locale))", bundle: .module)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let energyToday = car.energyToday {
                DashboardRow(name: String(localized: "Charged today", bundle: .module), value: DashboardFormat.kilowattHours(energyToday, locale: locale))
            }
            VStack(alignment: .leading, spacing: 4) {
                if latestCharges.isEmpty {
                    Text("No charge in the last 7 days", bundle: .module)
                } else {
                    Text("Last charges", bundle: .module)
                    ForEach(latestCharges, id: \.start) { charge in
                        Text(DashboardFormat.charge(charge, isRunning: car.state == .charging && charge == car.charges.last, timeZone: timeZone, locale: locale))
                            .monospacedDigit()
                    }
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }

    /// Newest first.
    private var latestCharges: [DateInterval] { car.charges.suffix(4).reversed() }
}

struct SolarTile: View {
    /// kWh since midnight.
    let solarToday: Double
    let isOutdated: Bool
    @Environment(\.locale) private var locale

    var body: some View {
        DashboardTile(title: String(localized: "Solar today", bundle: .module), isOutdated: isOutdated) {
            DashboardFigure(text: DashboardFormat.kilowattHours(solarToday, locale: locale), color: .green)
            // The plugin passes on the wallbox controller's solar meter, which nobody has checked against the inverter yet.
            Text("Provisional: the solar meter is not verified yet.", bundle: .module)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Previews

#Preview("Electricity and gas") {
    let energy = DashboardPreviewData.energy
    ScrollView {
        VStack(spacing: 16) {
            OutdoorTemperatureTile(energy: energy, isOutdated: false)
            ElectricityTodayTile(energy: energy, isOutdated: false)
            ElectricityDaysTile(energy: energy, isOutdated: true)
            MonthsTile(title: "Gas per month", unit: "m³", color: .blue, buckets: energy.gasMonths, timeZone: energy.timeZone, isOutdated: false)
        }
        .padding(16)
    }
    .background(HeatingPalette.screen)
}

#Preview("Heat pump, car and solar") {
    let energy = DashboardPreviewData.energy
    ScrollView {
        VStack(spacing: 16) {
            HeatPumpTile(measurements: energy.heatPump, isOutdated: false)
            if let car = energy.car {
                CarTile(car: car, timeZone: energy.timeZone, isOutdated: false)
            }
            SolarTile(solarToday: 1.4, isOutdated: false)
        }
        .padding(16)
    }
    .background(HeatingPalette.screen)
}
