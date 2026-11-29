//
//  PingDeadlineTests.swift
//  HomeAutomationKit
//

#if !os(Linux)
import Foundation
@testable import StarActorSystem
import Testing

struct PingDeadlineTests {

    @Test("A ping that never gets a pong fails with a timeout after the deadline")
    func missingPongTimesOut() async {
        await #expect(throws: URLSessionWebSocketTransport.PingError.self) {
            try await URLSessionWebSocketTransport.ping(deadline: .milliseconds(50)) {
                // a dead connection: the pong never arrives
                try await Task.sleep(for: .seconds(3600))
            }
        }
    }

    @Test("A ping answered in time succeeds")
    func pongInTime() async throws {
        try await URLSessionWebSocketTransport.ping(deadline: .seconds(5)) {}
    }

    @Test("A ping error is passed through")
    func pingErrorPassesThrough() async {
        struct Boom: Error {}
        await #expect(throws: Boom.self) {
            try await URLSessionWebSocketTransport.ping(deadline: .seconds(5)) { throw Boom() }
        }
    }
}
#endif
