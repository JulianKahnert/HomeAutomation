//
//  ConfigStateTests.swift
//
//  How the client reads the config state out of the answer of `GET /health`.
//

import Foundation
import ServerClient
import Testing

@Suite("ConfigState")
struct ConfigStateTests {
    private func parse(_ status: Int, _ body: String) throws -> ConfigState? {
        try ConfigState.parse(status: status, data: Data(body.utf8))
    }

    @Test("a healthy answer carries the state")
    func healthyAnswer() throws {
        #expect(try parse(200, #"{"configComplete":false,"skippedAutomations":2}"#) == ConfigState(isComplete: false, skippedAutomations: 2))
    }

    @Test("an unhealthy answer carries the state too")
    func unhealthyAnswer() throws {
        #expect(try parse(503, #"{"error":true,"reason":"down","configComplete":false,"skippedAutomations":1}"#) == ConfigState(isComplete: false, skippedAutomations: 1))
    }

    @Test("an older server without the fields gives nil")
    func olderServer() throws {
        #expect(try parse(200, #"{"jobs":{}}"#) == nil)
        #expect(try parse(503, #"{"error":true,"reason":"down"}"#) == nil)
    }

    @Test("a malformed healthy answer is an error, not an older server")
    func malformedHealthyAnswer() {
        #expect(throws: (any Error).self) { try parse(200, "not json") }
    }

    @Test("an unhealthy answer that is not ours (a proxy page) gives nil")
    func foreignUnhealthyAnswer() throws {
        #expect(try parse(503, "<html>Bad gateway</html>") == nil)
    }
}
