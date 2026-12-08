//
//  HistoryCursorBindingTests.swift
//  HomeAutomationServer
//

import Foundation
import MySQLNIO
@testable import ServerKit
import Testing

/// The cursor of a history page is compared with the stored `DATETIME(6)` in the database, so the date it binds has to
/// reach MySQL as exactly its microsecond (mysql-nio truncates the fraction of a `Date`).
@Suite("History cursor binding")
struct HistoryCursorBindingTests {
    @Test("the bound date reaches MySQL as the very microsecond of the cursor, around the magnitudes of real timestamps")
    func boundDateSurvivesTheTruncation() {
        var generator = SystemRandomNumberGenerator()
        var cases: [Int64] = [1_800_000_000_123_457, 1_800_000_000_000_001, 1_800_000_000_999_999, 1_700_000_000_000_000, 1_234_567_890_123_456]
        for _ in 0..<20_000 { cases.append(Int64.random(in: 1_500_000_000_000_000...2_500_000_000_000_000, using: &generator)) }
        for micros in cases {
            let time = MySQLTime(date: Microseconds.bound(micros))
            let seconds = micros / 1_000_000
            #expect(time.microsecond == UInt32(micros % 1_000_000), "\(micros)")
            #expect(Int64(time.date?.timeIntervalSince1970 ?? 0) == seconds, "\(micros)")
        }
    }

    @Test("the exact date alone is what truncates one microsecond short")
    func theNaiveDateLosesAMicrosecond() {
        let naive = (1_800_000_000_000_001...1_800_000_000_002_000).filter { micros in
            MySQLTime(date: Date(timeIntervalSince1970: Double(micros) / 1_000_000)).microsecond != UInt32(micros % 1_000_000)
        }
        #expect(!naive.isEmpty, "the failure the bound date avoids is real")
    }

    @Test("a cursor keeps integer microseconds through its text and compares exactly")
    func cursorKeepsMicroseconds() throws {
        let cursor = HistoryCursor(timestamp: Date(timeIntervalSince1970: 1_800_000_000.123457), id: 9)
        #expect(cursor.micros == 1_800_000_000_123_457)
        #expect(HistoryCursor(cursor.text) == cursor)
        #expect(MySQLTime(date: cursor.boundTimestamp).microsecond == 123_457)
        let tied = PropertyChange(id: 8, timestamp: Date(timeIntervalSince1970: 1_800_000_000.123457), value: nil, origin: "")
        let sameTime = PropertyChange(id: 9, timestamp: Date(timeIntervalSince1970: 1_800_000_000.123457), value: nil, origin: "")
        let older = PropertyChange(id: 99, timestamp: Date(timeIntervalSince1970: 1_800_000_000.123456), value: nil, origin: "")
        #expect(cursor.precedes(tied) && !cursor.precedes(sameTime) && cursor.precedes(older))
    }
}
