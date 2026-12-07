//
//  FireplaceContentStateTests.swift
//  HomeAutomationKitTests
//

import Foundation
import HAModels
import Testing

@Suite("FireplaceContentState")
struct FireplaceContentStateTests {
    private let since = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("A content state without a kind decodes as a question")
    func decodesWithoutKind() throws {
        let json = #"{"roomId":"R","since":"2027-01-15T08:00:00Z","endsAt":"2027-01-15T08:30:00Z"}"#

        let state = try JSONDecoder().decode(FireplaceContentState.self, from: Data(json.utf8))

        #expect(state.kind == .question)
        #expect(state.roomId == "R")
    }

    @Test("The kind survives encoding and decoding")
    func roundTrip() throws {
        let reminder = FireplaceContentState(roomId: "R", since: since, endsAt: since.addingTimeInterval(1_800), kind: .reminder)

        let decoded = try JSONDecoder().decode(FireplaceContentState.self, from: JSONEncoder().encode(reminder))

        #expect(decoded == reminder)
        #expect(decoded.kind == .reminder)
    }

    @Test("The initializer defaults to a question and the end update is one")
    func defaults() {
        #expect(FireplaceContentState(roomId: "R", since: since, endsAt: since).kind == .question)
        #expect(FireplaceContentState.ended.kind == .question)
    }
}
