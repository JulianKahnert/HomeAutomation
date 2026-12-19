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
    private let recorded = Mutex<[(headers: [String: String], body: Data)]>([])

    init(_ behaviors: [String: Behavior] = [:]) {
        self.behaviors = behaviors
    }

    var sentTokens: [String] { sent.withLock { $0 } }

    var collapseIDs: [String] { collapse.withLock { $0 } }

    /// The headers and the JSON body of every request.
    var requests: [(headers: [String: String], body: [String: Any])] {
        recorded.withLock { $0 }.map { ($0.headers, (try? JSONSerialization.jsonObject(with: $0.body)) as? [String: Any] ?? [:]) }
    }

    func openGate() { gate.continuation.finish() }

    func send(_ request: APNSRequest<some APNSMessage>) async throws -> APNSResponse {
        sent.withLock { $0.append(request.deviceToken) }
        let body = (try? JSONEncoder().encode(request.message)) ?? Data()
        recorded.withLock { $0.append((request.headers, body)) }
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

    func testTimeSensitiveAlertIsSentWithTheHighestPriorityAndSound() async throws {
        let client = FakeAPNSClient()
        let service = try await makeService(rows: [row("phone", token: "a")], client: client)

        try await service.sendNotification(title: "t", message: "m", id: "1", category: nil, interruptionLevel: .timeSensitive)

        let request = try XCTUnwrap(client.requests.first)
        let aps = try XCTUnwrap(request.body["aps"] as? [String: Any])
        XCTAssertEqual(aps["interruption-level"] as? String, "time-sensitive")
        XCTAssertEqual(aps["relevance-score"] as? Double, 1.0)
        XCTAssertEqual(aps["sound"] as? String, "default")
        XCTAssertEqual(request.headers["apns-priority"], "10")
    }

    func testPassiveAlertIsSilentAndLowPriority() async throws {
        let client = FakeAPNSClient()
        let service = try await makeService(rows: [row("phone", token: "a")], client: client)

        try await service.sendNotification(title: "t", message: "m", id: "1", category: nil, interruptionLevel: .passive)

        let request = try XCTUnwrap(client.requests.first)
        let aps = try XCTUnwrap(request.body["aps"] as? [String: Any])
        XCTAssertEqual(aps["interruption-level"] as? String, "passive")
        XCTAssertNil(aps["sound"])
        XCTAssertEqual(request.headers["apns-priority"], "5")
    }

    func testActiveAlertPlaysTheDefaultSound() async throws {
        let client = FakeAPNSClient()
        let service = try await makeService(rows: [row("phone", token: "a")], client: client)

        try await service.sendNotification(title: "t", message: "m", id: "1", category: nil, interruptionLevel: .active)

        let aps = try XCTUnwrap(client.requests.first?.body["aps"] as? [String: Any])
        XCTAssertEqual(aps["interruption-level"] as? String, "active")
        XCTAssertEqual(aps["sound"] as? String, "default")
        XCTAssertNil(aps["relevance-score"])
    }

    func testPlainAlertStaysSilentAndActive() async throws {
        let client = FakeAPNSClient()
        let service = try await makeService(rows: [row("phone", token: "a")], client: client)

        try await service.sendNotification(title: "t", message: "m", id: "1", category: nil)

        let aps = try XCTUnwrap(client.requests.first?.body["aps"] as? [String: Any])
        XCTAssertNil(aps["interruption-level"])
        XCTAssertNil(aps["sound"])
    }

    func testRetractIsASilentBackgroundPushWithTheNotificationId() async throws {
        let client = FakeAPNSClient()
        let service = try await makeService(rows: [row("phone", token: "a")], client: client)

        try await service.retractNotification(id: "send-notification|kamin")

        XCTAssertEqual(client.sentTokens, ["a"])
        let request = try XCTUnwrap(client.requests.first)
        XCTAssertEqual(request.headers["apns-push-type"], "background")
        XCTAssertEqual(request.headers["apns-priority"], "5")
        let aps = try XCTUnwrap(request.body["aps"] as? [String: Any])
        XCTAssertEqual(aps["content-available"] as? Int, 1)
        XCTAssertNil(aps["alert"])
        XCTAssertEqual(request.body["retractNotificationId"] as? String, "send-notification|kamin")
        XCTAssertEqual(request.body["retractThreadId"] as? String, "send-notification|kamin")
    }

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

    // MARK: starting live activities

    private func startOrUpdate(_ service: PushNotifcationService, activity: String = "window") async {
        await service.startOrUpdateLiveActivity(contentState: LiveState(value: 1), activityName: activity, options: LiveActivityOptions(priority: .high))
    }

    private func events(_ client: FakeAPNSClient) -> [String] {
        client.requests.compactMap { ($0.body["aps"] as? [String: Any])?["event"] as? String }
    }

    /// iOS keeps a push-to-start token after it was used, and the fireplace question shares it with the window.
    func testStartKeepsTheStartTokenOfEveryActivityType() async throws {
        let client = FakeAPNSClient()
        let service = try await makeService(rows: [row("A", token: "s", type: "liveActivityStart", activity: "window"),
                                                   row("A", token: "s", type: "liveActivityStart", activity: "fireplace")], client: client)
        await startOrUpdate(service)
        XCTAssertEqual(events(client), ["start"])
        XCTAssertTrue(tables.deletions.isEmpty)

        await startOrUpdate(service, activity: "fireplace")
        XCTAssertEqual(events(client), ["start", "start"])
    }

    func testSecondDeliveryBeforeTheUpdateTokenDoesNotStartAgain() async throws {
        let client = FakeAPNSClient()
        let service = try await makeService(rows: [row("A", token: "s", type: "liveActivityStart", activity: "window")], client: client)
        await startOrUpdate(service)
        await startOrUpdate(service)
        XCTAssertEqual(events(client), ["start"])
    }

    /// The app never answered the start (it was not woken): the end reaches no update token, and one more start per open
    /// period would pile up activities nobody can update or end.
    func testEndDoesNotFreeADeviceWhoseAppNeverAnswered() async throws {
        let client = FakeAPNSClient()
        let service = try await makeService(rows: [row("A", token: "s", type: "liveActivityStart", activity: "window")], client: client)
        await startOrUpdate(service)
        await end(service)
        await startOrUpdate(service)
        // The in-memory database ignores the query filters, so the end also goes to the start token's row; only the starts count.
        XCTAssertEqual(events(client).filter { $0 == "start" }, ["start"])
    }

    /// The app runs again and reported its activities: a start that never reached the device no longer blocks the next one.
    func testStartsAgainAfterTheAppSyncedItsActivities() async throws {
        let client = FakeAPNSClient()
        let service = try await makeService(rows: [row("A", token: "s", type: "liveActivityStart", activity: "window")], client: client)
        await startOrUpdate(service)
        await service.liveActivityTokensSynced(deviceName: "A", activityType: "fireplace")
        await service.liveActivityTokensSynced(deviceName: "B", activityType: "window")
        await startOrUpdate(service)
        XCTAssertEqual(events(client), ["start"])

        await service.liveActivityTokensSynced(deviceName: "A", activityType: "window")
        await startOrUpdate(service)
        XCTAssertEqual(events(client), ["start", "start"])
    }

    /// A reinstalled app registers under a new device name; the row of the old name can hold the same token.
    func testOneStartPerTokenStringAcrossDeviceNames() async throws {
        let client = FakeAPNSClient()
        let service = try await makeService(rows: [row("old", token: "s", type: "liveActivityStart", activity: "window"),
                                                   row("new", token: "s", type: "liveActivityStart", activity: "window"),
                                                   row("other", token: "t", type: "liveActivityStart", activity: "window")], client: client)
        await startOrUpdate(service)
        XCTAssertEqual(client.sentTokens.sorted(), ["s", "t"])
    }

    /// The update token arrived and went again (the resident removed the activity): the next delivery starts a new one.
    func testStartsAgainOnceTheUpdateTokenWasRegistered() async throws {
        let client = FakeAPNSClient()
        let service = try await makeService(rows: [row("A", token: "s", type: "liveActivityStart", activity: "window")], client: client)
        await startOrUpdate(service)
        await registered(service, token: "u")
        await startOrUpdate(service)
        XCTAssertEqual(events(client), ["start", "start"])
    }

    func testFailedStartIsTriedAgain() async throws {
        let client = FakeAPNSClient(["s": .fail(apnsError(503, "ServiceUnavailable"))])
        let service = try await makeService(rows: [row("A", token: "s", type: "liveActivityStart", activity: "window")], client: client)
        await startOrUpdate(service)
        await startOrUpdate(service)
        XCTAssertEqual(client.sentTokens, ["s", "s"])
        XCTAssertTrue(tables.deletions.isEmpty)
    }

    func testStartTokenApplePermanentlyRejectsIsDeleted() async throws {
        let client = FakeAPNSClient(["s": .fail(apnsError(410, "Unregistered"))])
        let service = try await makeService(rows: [row("A", token: "s", type: "liveActivityStart", activity: "window")], client: client)
        await startOrUpdate(service)
        XCTAssertTrue(deleted("s"))
    }

    // MARK: sync of the update tokens

    /// The in-memory database records a delete by the ids it filters, so a sync test finds a token by its row id.
    private var syncIDs: [String: UUID] = [:]

    private func deletedByID(_ token: String) -> Bool {
        guard let id = syncIDs[token] else { return false }
        return tables.deletions.contains { $0.contains(id.uuidString) }
    }

    private func timedRow(_ name: String, token: String, type: String = "liveActivityUpdate", activity: String? = "window", age: TimeInterval) -> [String: any Sendable] {
        var result = row(name, token: token, type: type, activity: activity)
        let id = UUID()
        syncIDs[token] = id
        result["id"] = id
        result["createdAt"] = Date().addingTimeInterval(-age)
        result["updatedAt"] = Date().addingTimeInterval(-age)
        return result
    }

    private func sync(_ service: PushNotifcationService, reported: [String], device: String = "A", activity: String = "window") async throws -> Int {
        try await PushNotifcationService.syncLiveActivityUpdateTokens(on: service.database(), deviceName: device, activityType: activity, reportedTokens: reported)
    }

    func testSyncDeletesStaleUpdateTokensAndKeepsReportedOnes() async throws {
        let service = try await makeService(rows: [timedRow("A", token: "stale", age: 3600),
                                                   timedRow("A", token: "alive", age: 3600)], client: FakeAPNSClient())
        let count = try await sync(service, reported: ["alive"])
        XCTAssertEqual(count, 1)
        XCTAssertTrue(deletedByID("stale"))
        XCTAssertFalse(deletedByID("alive"))
    }

    func testSyncWithAnEmptyListDeletesAllUpdateTokensOfTheDeviceAndType() async throws {
        let service = try await makeService(rows: [timedRow("A", token: "u1", age: 3600),
                                                   timedRow("A", token: "u2", activity: "fireplace", age: 3600)], client: FakeAPNSClient())
        let count = try await sync(service, reported: [])
        XCTAssertEqual(count, 1)
        XCTAssertTrue(deletedByID("u1"))
        XCTAssertFalse(deletedByID("u2"))
    }

    func testSyncKeepsRecentlyRegisteredTokens() async throws {
        let service = try await makeService(rows: [timedRow("A", token: "fresh", age: 30),
                                                   timedRow("A", token: "old", age: 600)], client: FakeAPNSClient())
        let count = try await sync(service, reported: [])
        XCTAssertEqual(count, 1)
        XCTAssertFalse(deletedByID("fresh"))
        XCTAssertTrue(deletedByID("old"))
    }

    func testSyncKeepsOtherDevicesAndOtherTokenTypes() async throws {
        let service = try await makeService(rows: [timedRow("B", token: "otherDevice", age: 3600),
                                                   timedRow("A", token: "start", type: "liveActivityStart", age: 3600),
                                                   timedRow("A", token: "push", type: "pushNotification", activity: nil, age: 3600)], client: FakeAPNSClient())
        let count = try await sync(service, reported: [])
        XCTAssertEqual(count, 0)
        XCTAssertTrue(tables.deletions.isEmpty)
    }

    // MARK: late update tokens

    private func registered(_ service: PushNotifcationService, token: String, activity: String = "window") async {
        await service.liveActivityUpdateTokenRegistered(DeviceToken(deviceName: "A", tokenString: token, tokenType: "liveActivityUpdate", activityType: activity))
    }

    func testUpdateTokenRegisteringAfterTheEndIsEndedAndDeleted() async throws {
        let client = FakeAPNSClient()
        let service = try await makeService(rows: [row("A", token: "u", type: "liveActivityUpdate", activity: "window")], client: client)
        await end(service)
        XCTAssertEqual(client.sentTokens, ["u"])

        await registered(service, token: "late")

        XCTAssertEqual(client.sentTokens, ["u", "late"])
        XCTAssertEqual(client.requests.last?.headers["apns-push-type"], "liveactivity")
        let aps = try XCTUnwrap(client.requests.last?.body["aps"] as? [String: Any])
        XCTAssertEqual(aps["event"] as? String, "end")
        XCTAssertTrue(deleted("late"))
    }

    func testLateUpdateTokenOfAnotherActivityTypeIsKept() async throws {
        let client = FakeAPNSClient()
        let service = try await makeService(rows: [], client: client)
        await end(service)
        await registered(service, token: "late", activity: "fireplace")
        XCTAssertTrue(client.sentTokens.isEmpty)
        XCTAssertTrue(tables.deletions.isEmpty)
    }

    func testUpdateTokenAfterAServerRestartIsKept() async throws {
        let client = FakeAPNSClient()
        let service = try await makeService(rows: [], client: client)
        await registered(service, token: "late")
        XCTAssertTrue(client.sentTokens.isEmpty)
        XCTAssertTrue(tables.deletions.isEmpty)
    }

    func testUpdateTokenWhileTheActivityRunsIsKept() async throws {
        let client = FakeAPNSClient()
        let service = try await makeService(rows: [row("A", token: "u", type: "liveActivityUpdate", activity: "window")], client: client)
        await end(service)
        await service.startOrUpdateLiveActivity(contentState: LiveState(value: 1), activityName: "window", options: LiveActivityOptions(priority: .high))
        let sentBefore = client.sentTokens.count

        await registered(service, token: "late")

        XCTAssertEqual(client.sentTokens.count, sentBefore)
        XCTAssertFalse(deleted("late"))
    }

    func testLateUpdateTokenIsKeptWhenTheEndFailsTemporarily() async throws {
        let client = FakeAPNSClient(["late": .fail(apnsError(503, "ServiceUnavailable"))])
        let service = try await makeService(rows: [], client: client)
        await end(service)
        await registered(service, token: "late")
        XCTAssertFalse(deleted("late"))
    }
}
