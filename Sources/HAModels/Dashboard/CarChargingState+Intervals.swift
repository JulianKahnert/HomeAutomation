//
//  CarChargingState+Intervals.swift
//  HAModels
//

import Foundation

extension CarChargingState {
    /// When the car charged within `start ... end`, oldest first, from the history of its `genericState`; a charge still running
    /// at the newest item ends at `end`.
    /// - Parameter items: In any order, with the last state before `start` for a charge that began before it.
    public static func chargeIntervals(in items: [EntityHistoryItem], from start: Date, to end: Date) -> [DateInterval] {
        // A text this build does not know ends a charge like any other state does.
        StateIntervals.intervals(items: items, isActive: { $0.stateText.map { $0 == charging.rawValue } }, from: start, to: end)
    }
}
