//
//  FireplaceCountdown.swift
//  ControllerFeatures
//

import Foundation
import HAModels

extension FireplaceContentState {
    /// The date range of the countdown to ``endsAt``, as seen at `now`.
    ///
    /// `Text(timerInterval:)` counts down from the length of the range, so the range starts at `now`, not at
    /// ``since``: the question is sent hours after the fireplace was switched on. A range of an `endsAt` in the past
    /// collapses to `endsAt...endsAt` and never inverts (which would crash).
    func countdownInterval(now: Date = .now) -> ClosedRange<Date> {
        min(now, endsAt)...endsAt
    }
}
