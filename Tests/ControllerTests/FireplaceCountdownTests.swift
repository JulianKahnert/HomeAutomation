//
//  FireplaceCountdownTests.swift
//  ControllerTests
//

@testable import Controller
import Foundation
import HAModels
import Testing

struct FireplaceCountdownTests {
    private let now = Date(timeIntervalSince1970: 100_000)

    private func state(since: TimeInterval, endsIn: TimeInterval) -> FireplaceContentState {
        FireplaceContentState(roomId: "room", since: now.addingTimeInterval(since), endsAt: now.addingTimeInterval(endsIn))
    }

    @Test func aQuestionSentHoursAfterSwitchOnCountsDownTheRemainingTime() {
        let interval = state(since: -2 * 3600, endsIn: 30 * 60).countdownInterval(now: now)

        #expect(interval.upperBound.timeIntervalSince(interval.lowerBound) == 30 * 60)
    }

    @Test func aReminderSentNowCountsDownItsFullTimeout() {
        let interval = state(since: 0, endsIn: 150 * 60).countdownInterval(now: now)

        #expect(interval.upperBound.timeIntervalSince(interval.lowerBound) == 150 * 60)
    }

    @Test func anEndInThePastIsAnEmptyRange() {
        let interval = state(since: -3 * 3600, endsIn: -60).countdownInterval(now: now)

        #expect(interval.lowerBound == interval.upperBound)
    }
}
