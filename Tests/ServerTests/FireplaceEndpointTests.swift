//
//  FireplaceEndpointTests.swift
//  HomeAutomationServer
//

import Foundation
import HAApplicationLayer
@testable import HAImplementations
@testable import HAModels
@testable import ServerKit
import StarActorSystem
import XCTVapor

final class FireplaceEndpointTests: XCTestCase {
    var app: Application!
    private let token = "fireplace-test-token"
    private var events: EventLog!
    private var storage: MemoryStorage!
    private let sender = EndRecordingSender()
    private var loop: Task<Void, Never>!
    private let fireplaceRoom = FireplaceRoom(home: testHome, room: "Wohnzimmer")
    private var roomID: RoomID { .test("Wohnzimmer") }
    private var stateKey: PropertyKey { PropertyKey(room: roomID, type: .fireplaceState) }
    private var questionKey: PropertyKey { PropertyKey(room: roomID, type: .fireplaceQuestion) }

    override func setUp() async throws {
        app = try await Application.make(.testing)
        app.environment.arguments = ["serve"]
        app.authToken = token
        app.authDisabled = false
        app.homeAutomationConfigService = HomeAutomationConfigService(persist: { _ in })
        app.automationService = try await makeAutomationService(automations: [])
        app.starActorSystem = StarActorSystem(name: "fireplace-tests")
        events = EventLog()
        storage = MemoryStorage()
        app.storageReader = storage
        // the room with the fireplace is in the configuration and in the directory
        app.configReader = StoredConfig(config: ConfigDTO(automations: [AnyAutomation.create(from: FireplaceTimeout(room: fireplaceRoom))]))
        app.functionDirectory = StaticFunctionDirectory([], levels: testLevels(rooms: [(testHome, "Wohnzimmer")]))
        // no adapter: the fireplace is the server's own state and needs none
        app.homeManager = await HomeManager(getAdapter: { nil },
                                            storageRepo: storage,
                                            notificationSender: sender,
                                            location: Location(latitude: 52.52, longitude: 13.405),
                                            directory: TestIDsDirectory(),
                                            onReportedChange: { [events, app] in
            events?.append($0)
            app?.homeEventSink.yield(.change($0))
        })
        loop = app.startEventLoop()
        try routes(app)
    }

    override func tearDown() async throws {
        loop.cancel()
        try await app.asyncShutdown()
        app = nil
    }

    private struct State: Decodable {
        let roomId: String
        let roomName: String
        let homeName: String
        let isOn: Bool
        let since: Date?
        let asksAt: Date?
        let isAsking: Bool?
        let endsAt: Date?
    }

    private var listPath: String { "/heating/fireplaces" }
    private var answerPath: String { "/heating/fireplaces/\(roomID.raw.uuidString)/answer" }

    /// The answer as the one fireplace it carries: the entry of the room in a list, or the answer of a question.
    private func request(_ method: HTTPMethod, _ path: String? = nil, token: String?, body: String? = nil) async throws -> (HTTPStatus, State?) {
        let path = path ?? listPath
        var status: HTTPStatus = .internalServerError
        var state: State?
        try await app.test(method,
                           path,
                           beforeRequest: { req in
            if let token { req.headers.add(name: .authorization, value: "Bearer \(token)") }
            if let body {
                req.headers.contentType = .json
                req.body = ByteBuffer(string: body)
            }
        }, afterResponse: { res async in
            status = res.status
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let data = Data(res.body.readableBytesView)
            state = (try? decoder.decode(State.self, from: data)) ?? (try? decoder.decode([State].self, from: data))?.first { $0.roomId == self.roomID.raw.uuidString }
        })
        return (status, state)
    }

    /// The app's way to switch the fireplace: the general route.
    @discardableResult
    private func switchFireplace(_ isOn: Bool) async throws -> HTTPStatus {
        let body = #"{"key":{"level":"room","id":"\#(roomID.raw.uuidString)","characteristicType":"fireplaceState"},"value":\#(isOn)}"#
        return try await request(.PUT, "/entities/state", token: token, body: body).0
    }

    func testGetRequiresAuthentication() async throws {
        let (status, _) = try await request(.GET, token: nil)
        XCTAssertEqual(status, .unauthorized)
    }

    func testUpdateTokenWithoutActivityTypeAnswersBadRequest() async throws {
        let body = #"{"deviceName":"phone","tokenString":"abc","tokenType":"liveActivityUpdate"}"#
        let (status, _) = try await request(.POST, "/pushdevices", token: token, body: body)
        XCTAssertEqual(status, .badRequest)
    }

    func testSyncRequiresAuthentication() async throws {
        let body = #"{"deviceName":"phone","activityType":"WindowAttributes","tokenStrings":[]}"#
        let (status, _) = try await request(.POST, "/liveactivitytokens/sync", token: nil, body: body)
        XCTAssertEqual(status, .unauthorized)
    }

    // MARK: - the HTTP seam of the fireplaces of the rooms

    private func put(_ body: String) async throws -> HTTPStatus {
        try await request(.PUT, "/entities/state", token: token, body: body).0
    }

    func testAFireplaceRoomKeyCanBeSetOverTheGeneralRoute() async throws {
        let status = try await put(#"{"key":{"level":"room","id":"\#(roomID.raw.uuidString)","characteristicType":"fireplaceState"},"value":true}"#)
        XCTAssertEqual(status, .ok)
        await storage.waitForChanges(1)
        let current = try await storage.getCurrent(stateKey)
        XCTAssertEqual(current?.isFireplaceOn, true)
        XCTAssertEqual(current?.origin, .app)
    }

    func testAKeyThatTheServerDoesNotOwnIsForbiddenAndStaysUnchanged() async throws {
        // the function of a device: a switch of HomeKit, set by the adapter's world, never by this route
        let function = FunctionID(UUID())
        let status = try await put(#"{"key":{"level":"function","id":"\#(function.raw.uuidString)","characteristicType":"switcher"},"value":true}"#)
        XCTAssertEqual(status, .forbidden)
        let asFireplace = try await put(#"{"key":{"level":"function","id":"\#(function.raw.uuidString)","characteristicType":"fireplaceState"},"value":true}"#)
        XCTAssertEqual(asFireplace, .forbidden)
        // a value of a room the app may not set (the plan target of the heating) is forbidden too
        let target = try await put(#"{"key":{"level":"room","id":"\#(roomID.raw.uuidString)","characteristicType":"energyPrice"},"value":0.3}"#)
        XCTAssertEqual(target, .forbidden)
        XCTAssertTrue(events.all.isEmpty)
    }

    func testTheListHasTheConfiguredFireplacesWithTheirRoomIds() async throws {
        let attic = FireplaceRoom(home: testHome, room: "Dachboden")
        app.configReader = StoredConfig(config: ConfigDTO(automations: [AnyAutomation.create(from: FireplaceTimeout(room: fireplaceRoom)),
                                                                        AnyAutomation.create(from: FireplaceReminder(room: attic, roomSensor: FunctionQuery(home: testHome, room: "Dachboden", kind: .temperatureSensor)))]))
        app.functionDirectory = StaticFunctionDirectory([], levels: testLevels(rooms: [(testHome, "Wohnzimmer"), (testHome, "Dachboden"), (testHome, "Keller")]))
        try await switchFireplace(true)
        await storage.waitForChanges(1)

        var listed: [State] = []
        try await app.test(.GET,
                           listPath,
                           beforeRequest: { req in
            req.headers.add(name: .authorization, value: "Bearer \(token)")
        }, afterResponse: { res async in
            XCTAssertEqual(res.status, .ok)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            listed = (try? decoder.decode([State].self, from: Data(res.body.readableBytesView))) ?? []
        })

        // sorted by home and room; the room without a fireplace (Keller) is no entry
        XCTAssertEqual(listed.map(\.roomName), ["Dachboden", "Wohnzimmer"])
        XCTAssertEqual(listed.map(\.roomId), [RoomID.test("Dachboden").raw.uuidString, roomID.raw.uuidString])
        XCTAssertEqual(listed.map(\.isOn), [false, true])
    }

    func testAFireplaceRoomTheDirectoryDoesNotKnowIsNotListedAndHasNoAnswer() async throws {
        app.functionDirectory = StaticFunctionDirectory([], levels: LevelDirectory())

        let (status, state) = try await request(.GET, token: token)
        XCTAssertEqual(status, .ok)
        XCTAssertNil(state)
        let (answered, _) = try await answer(stillOn: false)
        XCTAssertEqual(answered, .notFound)
    }

    func testThePutRouteIsGone() async throws {
        let (status, _) = try await request(.PUT, token: token, body: #"{"isOn":true}"#)
        XCTAssertEqual(status, .notFound)
    }

    func testNeverSwitchedIsOff() async throws {
        let (status, state) = try await request(.GET, token: token)
        XCTAssertEqual(status, .ok)
        XCTAssertEqual(state?.isOn, false)
        XCTAssertNil(state?.since)
    }

    func testSwitchOnHoldsAtOnceAndGetSaysSinceAndEnd() async throws {
        let before = Date()
        let putStatus = try await switchFireplace(true)
        XCTAssertEqual(putStatus, .ok)
        // the read side answers from the database, which the background queue fills
        await storage.waitForChanges(1)

        let (status, state) = try await request(.GET, token: token)
        XCTAssertEqual(status, .ok)
        XCTAssertEqual(state?.isOn, true)
        let since = try XCTUnwrap(state?.since)
        XCTAssertEqual(since.timeIntervalSince1970, before.timeIntervalSince1970, accuracy: 5)
        XCTAssertEqual(try XCTUnwrap(state?.asksAt).timeIntervalSince1970, since.addingTimeInterval(Fireplace.maxDuration).timeIntervalSince1970, accuracy: 1)
        let endsAt = since.addingTimeInterval(Fireplace.maxDuration + Fireplace.answerTimeout)
        XCTAssertEqual(try XCTUnwrap(state?.endsAt).timeIntervalSince1970, endsAt.timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual(state?.isAsking, false)
        // the rooms that follow the fireplace hear it as a change with origin app
        XCTAssertEqual(events.all.map(\.origin), [.app])
        XCTAssertEqual(events.all.first?.key, stateKey)
    }

    func testSwitchOffHoldsAtOnce() async throws {
        try await switchFireplace(true)
        try await switchFireplace(false)
        await storage.waitForChanges(2)

        let (_, read) = try await request(.GET, token: token)
        XCTAssertEqual(read?.isOn, false)
        XCTAssertEqual(events.all.compactMap { $0.isFireplaceOn }, [true, false])
    }

    @discardableResult
    private func answer(stillOn: Bool) async throws -> (HTTPStatus, State?) {
        try await request(.POST, answerPath, token: token, body: #"{"stillOn":\#(stillOn)}"#)
    }

    private var dismissPath: String { "/heating/fireplaces/\(roomID.raw.uuidString)/dismiss-reminder" }

    func testDismissingTheReminderEndsTheLiveActivitiesAndChangesNoState() async throws {
        let (status, _) = try await request(.POST, dismissPath, token: token)

        XCTAssertEqual(status, .noContent)
        let endedTypes = await sender.endedTypes
        XCTAssertEqual(endedTypes, [FireplaceContentState.activityTypeName])
        XCTAssertTrue(events.all.isEmpty)
    }

    func testDismissingTheReminderOfARoomWithoutFireplaceIsNotFound() async throws {
        app.functionDirectory = StaticFunctionDirectory([], levels: LevelDirectory())

        let (status, _) = try await request(.POST, dismissPath, token: token)

        XCTAssertEqual(status, .notFound)
    }

    func testDismissingTheReminderRequiresAuthentication() async throws {
        let (status, _) = try await request(.POST, dismissPath, token: nil)
        XCTAssertEqual(status, .unauthorized)
    }

    func testAnswerRequiresAuthentication() async throws {
        let (status, _) = try await request(.POST, answerPath, token: nil, body: #"{"stillOn":true}"#)
        XCTAssertEqual(status, .unauthorized)
    }

    func testAnswerNoSwitchesTheFireplaceOff() async throws {
        try await switchFireplace(true)
        await storage.waitForChanges(1)

        let (status, state) = try await answer(stillOn: false)
        XCTAssertEqual(status, .ok)
        XCTAssertEqual(state?.isOn, false)
        await storage.waitForChanges(2)
        let stored = try await Fireplace.states(from: storage)[roomID]
        XCTAssertEqual(stored, .off)
        XCTAssertEqual(events.all.last?.key, stateKey)
        XCTAssertEqual(events.all.last?.origin, .app)
    }

    func testAnswerYesSetsTheNextQuestionAhead() async throws {
        try await switchFireplace(true)
        await storage.waitForChanges(1)
        let before = Date()

        let (status, state) = try await answer(stillOn: true)
        XCTAssertEqual(status, .ok)
        XCTAssertEqual(state?.isOn, true)
        XCTAssertEqual(state?.isAsking, false)
        let asksAt = before.addingTimeInterval(Fireplace.maxDuration)
        XCTAssertEqual(try XCTUnwrap(state?.asksAt).timeIntervalSince1970, asksAt.timeIntervalSince1970, accuracy: 5)
        // the fireplace stays on; the question entity changed with origin app, which FireplaceTimeout hears
        XCTAssertEqual(events.all.last?.key, questionKey)
        XCTAssertEqual(events.all.last?.origin, .app)
        XCTAssertEqual(events.all.filter { $0.key == stateKey }.count, 1)
    }

    func testAnswerYesWhileOffChangesNothing() async throws {
        let (status, state) = try await answer(stillOn: true)
        XCTAssertEqual(status, .ok)
        XCTAssertEqual(state?.isOn, false)
        XCTAssertTrue(events.all.isEmpty)
    }

    func testRepeatedOnKeepsTheStartAndTellsNobody() async throws {
        try await switchFireplace(true)
        await storage.waitForChanges(1)
        let firstStates = try await Fireplace.states(from: storage)
        let first = try XCTUnwrap(firstStates[roomID])
        let since = try XCTUnwrap(first.since)
        // the clock moves on, so a repeat that restarted the fireplace would carry a later start
        while Date() <= since { try await Task.sleep(for: .milliseconds(1)) }

        try await switchFireplace(true)

        let secondStates = try await Fireplace.states(from: storage)
        let second = try XCTUnwrap(secondStates[roomID])
        XCTAssertEqual(second.since, since)
        XCTAssertEqual(events.all.count, 1)
    }
}

/// The changes the automations were told about.
private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Reading] = []

    var all: [Reading] { lock.withLock { items } }
    func append(_ item: Reading) { lock.withLock { items.append(item) } }
}

struct SilentSender: NotificationSender {
    func retractNotification(id: String) async throws {}

    func sendNotification(title: String, message: String, id: String, category: String?, interruptionLevel: InterruptionLevel?) async throws {}
    func startOrUpdateLiveActivity<ContentState: Encodable & Sendable>(contentState: ContentState, activityName: String, options: LiveActivityOptions) async {}
    func endAllLiveActivities<ContentState: Encodable & Sendable>(ofActivityType activityType: String, finalContentState: ContentState) async {}
}

private actor EndRecordingSender: NotificationSender {
    private(set) var endedTypes: [String] = []

    func retractNotification(id: String) async throws {}

    func sendNotification(title: String, message: String, id: String, category: String?, interruptionLevel: InterruptionLevel?) async throws {}
    func startOrUpdateLiveActivity<ContentState: Encodable & Sendable>(contentState: ContentState, activityName: String, options: LiveActivityOptions) async {}
    func endAllLiveActivities<ContentState: Encodable & Sendable>(ofActivityType activityType: String, finalContentState: ContentState) async {
        endedTypes.append(activityType)
    }
}
