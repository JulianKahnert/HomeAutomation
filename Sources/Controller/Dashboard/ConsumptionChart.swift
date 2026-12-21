//
//  ConsumptionChart.swift
//  ControllerFeatures
//

import Charts
import SwiftUI

/// One bar per period, lighter while the period is incomplete, and a line for the same period of the previous year.
struct ConsumptionChart: View {
    let bars: [ConsumptionBar]
    let unit: String
    let color: Color
    @Environment(\.locale) private var locale

    var body: some View {
        Chart {
            ForEach(bars) { bar in
                if let amount = bar.amount {
                    BarMark(x: .value(ChartLabel.time, bar.id), y: .value(unit, amount), width: .ratio(0.65))
                        .foregroundStyle(color.opacity(bar.isPartial ? 0.4 : 1))
                        .accessibilityLabel(Text(verbatim: bar.name))
                        .accessibilityValue(Text(verbatim: spoken(amount, isPartial: bar.isPartial)))
                }
                if let previousAmount = bar.previousAmount {
                    RectangleMark(x: .value(ChartLabel.time, bar.id), y: .value(unit, previousAmount), width: .ratio(0.9), height: .fixed(3))
                        .foregroundStyle(Color.primary.opacity(bar.isPreviousPartial ? 0.4 : 1))
                        .accessibilityLabel(Text("\(bar.name), previous year", bundle: .module))
                        .accessibilityValue(Text(verbatim: spoken(previousAmount, isPartial: bar.isPreviousPartial)))
                }
            }
        }
        // Keeps the place of a period without a value.
        .chartXScale(domain: bars.map(\.id))
        .chartXAxis {
            AxisMarks { value in
                AxisValueLabel {
                    if let id = value.as(String.self), let bar = bars.first(where: { $0.id == id }) {
                        Text(verbatim: bar.axisLabel)
                    }
                }
            }
        }
        .frame(height: 160)
    }

    private func spoken(_ amount: Double, isPartial: Bool) -> String {
        let text = "\(DashboardFormat.amount(amount, locale: locale)) \(unit)"
        return isPartial ? String(localized: "\(text) so far", bundle: .module) : text
    }
}

#Preview {
    if let comparison = YearComparison(DashboardPreviewData.energy.electricityMonths, timeZone: HeatingPreviewData.timeZone, locale: .current) {
        ConsumptionChart(bars: comparison.bars, unit: "kWh", color: .orange)
            .padding(16)
    }
}
