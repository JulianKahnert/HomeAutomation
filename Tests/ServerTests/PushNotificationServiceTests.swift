//
//  PushNotificationServiceTests.swift
//  HomeAutomationServer
//

@preconcurrency import APNSCore
import Fluent
import Foundation
import HAModels
@testable import ServerKit
import Synchronization
import XCTVapor

/// Answers every request by the device token it is addressed to.
private final class FakeAPNSClient: APNSClientProtocol, Sendable {
    enum Behavior: Sendable {
        /// Waits until it is cancelled.
        case stall
        /// Waits on a gate that is never opened and ignores cancellation.
        case stallIgnoringCancellation
        case fail(any Error)
    }

    private let behaviors: [String: Behavior]
    private let sent = Mutex<[String]>([])
    private let collapse = Mutex<[String]>([])
    private let gate = AsyncStream<Void>.makeStream()

    init(_ behaviors: [String: Behavior] = [:]) {
        self.behaviors = behaviors
    }

    var sentTokens: [String] { sent.withLock { $0 } }

    var collapseIDs: [String] { collapse.withLock { $0 } }

    func openGate() { gate.continuation.finish() }

    func send(_ request: APNSRequest<some APNSMessage>) async throws -> APNSResponse {
        sent.withLock { $0.append(request.deviceToken) }
        if let id = request.collapseID { collapse.withLock { $0.append(id) } }
        switch behaviors[request.deviceToken] {
        case .none:
            return APNSResponse(apnsID: UUID(), apnsUniqueID: nil)
        case .fail(let error):
            throw error
        case .stall:
            try await Task.sleep(for: .seconds(60))
            return APNSResponse(apnsID: UUID(), apnsUniqueID: nil)
        case .stallIgnoringCancellation:
            for await _ in gate.stream {}
            return APNSResponse(apnsID: UUID(), apnsUniqueID: nil)
        }
    }

    func shutdown() async throws {}
}

private struct LiveState: Encodable, Sendable {
    let value: Int
}

private func apnsError(_ status: Int, _ reason: String) -> APNSError {
    // `APNSErrorResponse` has no public initializer, it is decoded from the response body.
    let response = try? JSONDecoder().decode(APNSErrorResponse.self, from: Data(#"{"reason":"\#(reason)"}"#.utf8))
    return APNSError(responseStatus: status, apnsResponse: response)
}

final class PushNotificationServiceTests: XCTestCase {
    private var tables: InMemoryTables!

    private var apps: [Application] = []

    override func tearDown() async throws {
        for app in apps { try await app.asyncShutdown() }
        apps = []
    }

    private func row(_ name: String, token: String, type: String = "pushNotification", activity: String? = nil) -> [String: any Sendable] {
        ["id": UUID(), "tokenString": token, "deviceName": name, "tokenType": type, "activityType": activity as String?]
    }

    /// Every service gets an application of its own: a Fluent database is not swapped after its first query.
    private func makeService(rows: [[String: any Sendable]], client: FakeAPNSClient, timeout: Duration = .seconds(10)) async throws -> PushNotifcationService {
        let app = try await Application.make(.testing)
        apps.append(app)
        let configuration = InMemoryDatabaseConfiguration(rows: [DeviceToken.schema: rows])
        tables = configuration.tables
        app.databases.use(configuration, as: DatabaseID(string: "in-memory"), isDefault: true)
        return PushNotifcationService(database: { app.db }, apnsClient: client, notificationTopic: "topic", requestTimeout: timeout)
    }

    private func deleted(_ token: String) -> Bool {
        tables.deletions.contains { $0.contains(token) }
    }

    // MARK: alerts

    func testPermanentRejectionDeletesTheToken() async throws {
        for reason in ["BadDeviceToken", "DeviceTokenNotForTopic", "Unregistered", "ExpiredToken"] {
            let client = FakeAPNSClient(["a": .fail(apnsError(410, reason))])
            let service = try await makeService(rows: [row("A", token: "a")], client: client)
            try await service.sendNotification(title: "t", message: "m", id: "1", category: nil)
            XCTAssertTrue(deleted("a"), reason)
        }
    }

    func testTemporaryFailuresKeepTheToken() async throws {
        let failures: [any Error] = [
            apnsError(503, "ServiceUnavailable"),
            apnsError(429, "TooManyRequests"),
            apnsError(500, "InternalServerError"),
            apnsError(403, "ExpiredProviderToken"),
            URLError(.notConnectedToInternet)
        ]
        for failure in failures {
            let client = FakeAPNSClient(["a": .fail(failure)])
            let service = try await makeService(rows: [row("A", token: "a")], client: client)
            try await service.sendNotification(title: "t", message: "m", id: "1", category: nil)
            XCTAssertFalse(deleted("a"), "\(failure)")
        }
    }

    func testFailureForOneDeviceDoesNotStopTheNext() async throws {
        let client = FakeAPNSClient(["a": .fail(URLError(.timedOut))])
        let service = try await makeService(rows: [row("A", token: "a"), row("B", token: "b")], client: client)
        try await service.sendNotification(title: "t", message: "m", id: "1", category: nil)
        XCTAssertEqual(client.sentTokens, ["a", "b"])
    }

    func testCancellationDeletesNothingAndStopsTheLoop() async throws {
        let client = FakeAPNSClient(["a": .stall])
        let service = try await makeService(rows: [row("A", token: "a"), row("B", token: "b")], client: client)
        let task = Task { try await service.sendNotification(title: "t", message: "m", id: "1", category: nil) }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        _ = try? await task.value
        XCTAssertEqual(client.sentTokens, ["a"])
        XCTAssertTrue(tables.deletions.isEmpty)
    }

    func testStalledRequestIsCutOffAndTheNextDeviceStillGetsItsPush() async throws {
        let client = FakeAPNSClient(["a": .stallIgnoringCancellation])
        defer { client.openGate() }
        let service = try await makeService(rows: [row("A", token: "a"), row("B", token: "b")], client: client, timeout: .milliseconds(100))
        let start = ContinuousClock.now
        try await service.sendNotification(title: "t", message: "m", id: "1", category: nil)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(5))
        XCTAssertEqual(client.sentTokens, ["a", "b"])
        XCTAssertTrue(tables.deletions.isEmpty)
    }

    func testCollapseIDsStayWithinAppleLimitAndAreStable() async throws {
        let long = "storage-noise-warning|\(UUID().uuidString)|temperature-sensor-level"
        XCTAssertGreaterThan(long.utf8.count, 64)
        let client = FakeAPNSClient()
        let service = try await makeService(rows: [row("A", token: "a")], client: client)
        for id in [long, long, "short-id", String(repeating: "ä", count: 40)] {
            try await service.sendNotification(title: "t", message: "m", id: id, category: nil)
        }
        let ids = client.collapseIDs
        XCTAssertEqual(ids.count, 4)
        XCTAssertTrue(ids.allSatisfy { $0.utf8.count <= 64 }, "\(ids)")
        XCTAssertEqual(ids[0], ids[1])
        XCTAssertEqual(ids[2], "short-id")
        XCTAssertNotEqual(PushNotifcationService.collapseID(for: long), PushNotifcationService.collapseID(for: long + "x"))
    }

    func testDefaultRequestDeadlineIsTenSeconds() {
        XCTAssertEqual(PushNotifcationService.defaultRequestTimeout, .seconds(10))
    }

    // MARK: ending live activities

    private func end(_ service: PushNotifcationService) async {
        await service.endAllLiveActivities(ofActivityType: "window", finalContentState: LiveState(value: 0))
    }

    func testEndingKeepsTheUpdateTokenOnATemporaryFailure() async throws {
        let client = FakeAPNSClient(["u": .fail(apnsError(503, "ServiceUnavailable"))])
        let service = try await makeService(rows: [row("A", token: "u", type: "liveActivityUpdate", activity: "window")], client: client)
        await end(service)
        XCTAssertTrue(tables.deletions.isEmpty)
    }

    func testEndingDeletesTheUpdateTokenOnAcceptance() async throws {
        let service = try await makeService(rows: [row("A", token: "u", type: "liveActivityUpdate", activity: "window")], client: FakeAPNSClient())
        await end(service)
        XCTAssertTrue(deleted("u"))
    }

    func testEndingDeletesTheUpdateTokenOnPermanentRejection() async throws {
        let client = FakeAPNSClient(["u": .fail(apnsError(410, "Unregistered"))])
        let service = try await makeService(rows: [row("A", token: "u", type: "liveActivityUpdate", activity: "window")], client: client)
        await end(service)
        XCTAssertTrue(deleted("u"))
    }
}
