//
//  DurationTests.swift
//  SharedTests
//

import Foundation
import Shared
import Testing

struct DurationTests {
    @Test func keepsFractionsOfASecond() {
        #expect(Duration.seconds(0.5).timeInterval == 0.5)
        #expect(Duration.seconds(1.25).timeInterval == 1.25)
        #expect(Duration.milliseconds(250).timeInterval == 0.25)
    }

    @Test func keepsWholeSeconds() {
        #expect(Duration.minutes(2).timeInterval == 120)
        #expect(Duration.days(1).timeInterval == 86_400)
    }
}
