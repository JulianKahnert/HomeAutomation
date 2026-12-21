//
//  DashboardLayout.swift
//  ControllerFeatures
//
//  Which tiles the Dashboard tab shows and in which column
//

import Foundation
import HAModels

/// The tiles in reading order.
enum DashboardTileKind: CaseIterable {
    case windows
    case electricityToday
    case outdoorTemperature
    case electricityDays
    case fireplace
    case heating
    case heatPump
    case electricityMonths
    case car
    case gasMonths
    case solar
    case runs
    case condition
}

enum DashboardLayout {
    /// The car, the solar panels and the fireplace have a tile only in a home that has them.
    static func tiles(energy: EnergyDashboard?, hasFireplace: Bool) -> [DashboardTileKind] {
        DashboardTileKind.allCases.filter { kind in
            switch kind {
            case .car: return energy?.car != nil
            case .solar: return energy?.solarToday != nil
            case .fireplace: return hasFireplace
            default: return true
            }
        }
    }

    /// One column on an iPhone, two or three on iPad and Mac; accessibility text sizes need the full width.
    static func columnCount(width: CGFloat, isAccessibilitySize: Bool) -> Int {
        if isAccessibilitySize || width < 700 { return 1 }
        return width < 1_100 ? 2 : 3
    }

    /// Deals the tiles out from left to right, so the first ones stand on top in every width.
    static func columns(_ tiles: [DashboardTileKind], count: Int) -> [[DashboardTileKind]] {
        (0..<count).map { column in
            stride(from: column, to: tiles.count, by: count).map { tiles[$0] }
        }
    }
}
