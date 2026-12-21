//
//  DashboardPreviewData.swift
//  ControllerFeatures
//
//  Sample data of the Dashboard tab, on the same fixed "now" as the heating previews
//

import Foundation
import HAModels

enum DashboardPreviewData {
    private static let now = HeatingPreviewData.now
    private static let home = HomeID(DevicePreviewData.home)
    private static let cellar = HeatingPreviewData.roomID(named: "Keller")

    static let energy = EnergyDashboard(
        outdoorTemperature: 4.5,
        heatPump: [
            measurement(PropertyKey(room: cellar, type: .genericTemperature, name: "Heizkreis Vorlauf"), 38),
            measurement(PropertyKey(room: cellar, type: .genericTemperature, name: "Heizkreis Rücklauf"), 32),
            measurement(PropertyKey(home: home, type: .hotWaterTemperature), 48),
            measurement(PropertyKey(home: home, type: .waterPressure), 1.6)
        ],
        currentPrice: 0.312,
        electricityToday: 11.8,
        costToday: 3.42,
        electricityDays: days([14.2, 19.6, 16.9, 25.1, nil, 28.3, 11.8]),
        electricityMonths: months(lastYear: [310, 290, 295, 280, 260, 190, 215, 230, 265, 350, 380, 430],
                                  thisYear: [520, 450, 350, 190, 195, 165, 60, 58, 80, 200, 440]),
        gasMonths: months(lastYear: [240, 225, 80, 35, 22, 0, 0, 0, 0, 0, 62, 120],
                          thisYear: [165, 130, 0, 0, 0, 0, 0, 0, 0, nil, 75]),
        solarToday: 2.7,
        car: EnergyDashboard.Car(state: .charging,
                                 since: now.addingTimeInterval(-3_600),
                                 energyToday: 7.4,
                                 charges: [
                                    DateInterval(start: now.addingTimeInterval(-3 * 86_400), duration: 9_000),
                                    DateInterval(start: now.addingTimeInterval(-3_600), end: now)
                                 ]),
        timeZone: HeatingPreviewData.timeZone
    )

    static let fireplaces = [
        FireplaceInfo(roomID: HeatingPreviewData.livingRoomID, roomName: "Wohnzimmer", homeName: "Zuhause", state: FireplaceState(isOn: true, since: Date()))
    ]

    /// The app with every part of the dashboard loaded.
    static var state: AppFeature.State {
        var state = AppFeature.State()
        state.dashboard.energy = energy
        state.dashboard.status = StatusPreviewData.status
        state.heating = HeatingPreviewData.state()
        state.heating.fireplaces = fireplaces
        state.heating.devices = DevicePreviewData.devices
        state.settings.windowContentState = .empty
        return state
    }

    private static func measurement(_ key: PropertyKey, _ value: Double) -> EnergyDashboard.Measurement {
        EnergyDashboard.Measurement(key: key, value: value, timestamp: now)
    }

    /// The last days up to today; today is still running.
    private static func days(_ amounts: [Double?]) -> [ConsumptionBucket] {
        let calendar = HeatingPreviewData.calendar
        let today = calendar.startOfDay(for: now)
        return amounts.enumerated().map { index, amount in
            let offset = index - amounts.count + 1
            return ConsumptionBucket(start: calendar.date(byAdding: .day, value: offset, to: today) ?? today, amount: amount, isPartial: offset == 0)
        }
    }

    /// The last amount belongs to the running month.
    private static func months(lastYear: [Double?], thisYear: [Double?]) -> [ConsumptionBucket] {
        let calendar = HeatingPreviewData.calendar
        let amounts = lastYear + thisYear
        let year = calendar.component(.year, from: now)
        return amounts.enumerated().compactMap { index, amount in
            calendar.date(from: DateComponents(year: year - 1, month: index + 1))
                .map { ConsumptionBucket(start: $0, amount: amount, isPartial: index == amounts.count - 1) }
        }
    }
}
