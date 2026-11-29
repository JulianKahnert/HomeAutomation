//
//  HistoryCursorTests.swift
//

import Foundation
@testable import Server
import Testing

struct HistoryCursorTests {
    private let start = Date(timeIntervalSince1970: 1_000)

    @Test func pageInsideTheRangeContinuesAtItsLastItem() {
        let last = start.addingTimeInterval(5)
        #expect(OpenAPIController.nextHistoryCursor(lastTimestamp: last, startDate: start) == last)
    }

    @Test func pageEndingWithThePreviousItemEndsThePagination() {
        #expect(OpenAPIController.nextHistoryCursor(lastTimestamp: start.addingTimeInterval(-5), startDate: start) == nil)
    }

    @Test func emptyPageEndsThePagination() {
        #expect(OpenAPIController.nextHistoryCursor(lastTimestamp: nil, startDate: start) == nil)
    }
}
