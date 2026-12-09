//
//  MeasuringPointEndpointTests.swift
//  HomeAutomationServer
//

import Foundation
import HAApplicationLayer
@testable import HAImplementations
@testable import HAModels
@testable import ServerKit
import StarActorSystem
import XCTVapor

/// Measuring points (glossary: Messstelle): two temperatures of one room told apart by the name in the key, from
/// `HomeManager.report` to the history and properties reads.
final class MeasuringPointEndpointTests: XCTestCase {
    private var app: Application!
    private var storage: MemoryStorage!
    private let token = "measuring-point-token"
    private let room = RoomName("Keller")
    private var roomID: RoomID { .test(room) }
    private let now = Date()

    override func setUp() async throws {
        app = try await Application.make(.testing)
        app.environment.arguments = ["serve"]
        app.authToken = token
        app.authDisabled = false
        app.configReader = StoredConfig(config: ConfigDTO(homes: [], automations: []))
        app.starActorSystem = StarActorSystem(name: "measuring-point-tests")
        storage = MemoryStorage()
        app.storageReader = storage
        app.functionDirectory = StaticFunctionDirectory([], levels: testLevels(rooms: [(testHome, room)]))
        let homeManager = await HomeManager(getAdapter: { nil },
                                            storageRepo: storage,
                                            notificationSender: SilentSender(),
                                            location: Location(latitude: 52.52, longitude: 13.405),
                                            directory: TestIDsDirectory())
        app.homeManager = homeManager
        try routes(app)
        // a row from before the name existed, then two measuring points of the same room
        let legacy = PropertyKey(room: roomID, type: .genericTemperature)
        try await storage.add(XCTUnwrap(EntityStorageItem(key: legacy, timestamp: now.addingTimeInterval(-300), value: .number(10), origin: .server)))
        try await homeManager.report(PropertyKey(room: roomID, type: .genericTemperature, name: "Vorlauf"), value: .number(41.5))
        try await homeManager.report(PropertyKey(room: roomID, type: .genericTemperature, name: "Rücklauf"), value: .number(33))
        await storage.waitForChanges(3)
    }

    override func tearDown() async throws {
        try await app.asyncShutdown()
        app = nil
    }

    private func send(_ method: HTTPMethod, _ path: String, body: [String: Any]? = nil) async throws -> Any {
        var data = Data()
        let token = token
        try await app.test(method,
                           path,
                           beforeRequest: { req in
                               req.headers.add(name: .authorization, value: "Bearer \(token)")
                               if let body {
                                   req.headers.contentType = .json
                                   req.body = ByteBuffer(data: try JSONSerialization.data(withJSONObject: body))
                               }
                           },
                           afterResponse: { res async in data = Data(res.body.readableBytesView) })
        return try JSONSerialization.jsonObject(with: data)
    }

    private func ref(_ name: String?) -> [String: Any] {
        var ref: [String: Any] = ["level": "room", "id": roomID.raw.uuidString, "characteristicType": "genericTemperature"]
        if let name { ref["name"] = name }
        return ref
    }

    private func history(of name: String?) async throws -> [String: Any] {
        let start = now.addingTimeInterval(-3_600).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let json = try await send(.POST, "/history/query", body: ["keys": [ref(name)], "start": start]) as? [String: Any]
        return try XCTUnwrap((json?["results"] as? [[String: Any]])?.first)
    }

    private func numbers(_ result: [String: Any]) -> [Double] {
        (result["entries"] as? [[String: Any]])?.compactMap { $0["n"] as? Double } ?? []
    }

    func testTwoMeasuringPointsOfOneRoomStaySeparateAndAnswerWithTheirName() async throws {
        let flow = try await history(of: "Vorlauf")
        let back = try await history(of: "Rücklauf")
        XCTAssertEqual(numbers(flow), [41.5])
        XCTAssertEqual(numbers(back), [33])
        XCTAssertEqual((flow["key"] as? [String: Any])?["name"] as? String, "Vorlauf")
        XCTAssertEqual(flow["unit"] as? String, "°C")
    }

    func testRowsWithoutANameStayReadable() async throws {
        let old = try await history(of: nil)
        XCTAssertEqual(numbers(old), [10])
        XCTAssertNil((old["key"] as? [String: Any])?["name"])
        let unknown = try await history(of: "Gibt es nicht")
        XCTAssertEqual(unknown["status"] as? String, "unknownKey")
    }

    func testThePropertiesFilterByName() async throws {
        let all = try await send(.GET, "/properties?type=genericTemperature") as? [[String: Any]]
        XCTAssertEqual(all?.count, 3)
        let flow = try await send(.GET, "/properties?type=genericTemperature&name=Vorlauf") as? [[String: Any]]
        XCTAssertEqual(flow?.count, 1)
        XCTAssertEqual((flow?.first?["key"] as? [String: Any])?["name"] as? String, "Vorlauf")
        XCTAssertEqual((flow?.first?["current"] as? [String: Any])?["n"] as? Double, 41.5)
    }

    func testANameLongerThanTheColumnIsRejected() async throws {
        let tooLong = String(repeating: "x", count: PropertyKey.maxNameLength + 1)
        let result = try await history(of: tooLong)
        XCTAssertEqual(result["status"] as? String, "invalidKey")
        let exact = try await history(of: String(repeating: "x", count: PropertyKey.maxNameLength))
        XCTAssertEqual(exact["status"] as? String, "unknownKey")
        let problem = try await send(.GET, "/properties?name=\(tooLong)") as? [String: Any]
        XCTAssertEqual(problem?["type"] as? String, "invalidName")
    }
}
