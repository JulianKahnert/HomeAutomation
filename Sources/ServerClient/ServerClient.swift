//
//  ServerClient.swift
//  HomeAutomation
//
//  Created by Julian Kahnert on 26.02.25.
//

import Foundation
import HAModels
import HTTPTypes
import Logging
import OpenAPIRuntime
import OpenAPIURLSession
import Synchronization

public final class ServerClient: Sendable {
    private static let logger = Logger(label: "ServerClient")
    let client: Client
    private let url: URL
    private let session: URLSession
    private let ownsSession: Bool
    // A Mutex because `invalidate()` may run on any thread while requests are in flight.
    private let invalidated = Mutex(false)
    let hooks: ClientHooks
    /// The heating rooms of the last answer with the `ETag` that came with it: the configuration changes with a deploy only.
    let heatingRoomsCache = Mutex<(etag: String, rooms: [HeatingRoomSources])?>(nil)

    /// The version of the HTTP contract this app is built for (`X-API-Version`).
    public static let supportedAPIVersion = 2

    /// The `X-API-Version` of the newest response; `nil` before the first one, or from a server that sends none (older than 2).
    /// An app can show "server too old" or "too new" by comparing it with ``supportedAPIVersion``.
    public var serverAPIVersion: Int? { hooks.value }

    public init(url: URL, authToken: String? = nil) {
        // Create URLSession with authentication header if token is provided
        let session: URLSession
        let ownsSession: Bool
        if let authToken = authToken, !authToken.isEmpty {
            let configuration = URLSessionConfiguration.default
            configuration.httpAdditionalHeaders = [
                "Authorization": "Bearer \(authToken)"
            ]
            session = URLSession(configuration: configuration)
            ownsSession = true
        } else {
            session = URLSession.shared
            ownsSession = false
        }

        self.url = url
        self.session = session
        self.ownsSession = ownsSession
        let box = ClientHooks()
        self.hooks = box
        self.client = Client(
            serverURL: url,
            configuration: Configuration(dateTranscoder: FractionalDateTranscoder()),
            transport: URLSessionTransport(configuration: .init(session: session)),
            middlewares: [box]
        )
    }

    /// A client over another transport; for tests.
    init(url: URL, transport: any ClientTransport) {
        self.url = url
        self.session = URLSession.shared
        self.ownsSession = false
        let box = ClientHooks()
        self.hooks = box
        self.client = Client(serverURL: url, configuration: Configuration(dateTranscoder: FractionalDateTranscoder()), transport: transport, middlewares: [box])
    }

    /// `true` after `invalidate()`.
    public var isInvalidated: Bool { invalidated.withLock { $0 } }

    /// Ends the client's own session once its running requests finished; a client without a token uses the shared
    /// session, which stays.
    public func invalidate() {
        invalidated.withLock { $0 = true }
        if ownsSession { session.finishTasksAndInvalidate() }
    }

    public func getAutomations() async throws -> [AutomationInfo] {
        let response = try await client.getAutomations()
        return try response.ok.body.json
            .map { automation in
                try AutomationInfo(name: automation.name,
                                   isActive: automation.isActive,
                                   isRunning: automation.isRunning,
                                   type: automation._type,
                                   recordsRuns: automation.recordsRuns ?? true,
                                   lastRun: automation.lastRun.map(AutomationRun.init),
                                   properties: (automation.properties ?? []).compactMap { property in
                                       UUID(uuidString: property.functionId).map {
                                           AutomationProperty(functionId: $0,
                                                              deviceId: property.deviceId.flatMap(UUID.init(uuidString:)),
                                                              deviceName: property.deviceName,
                                                              roomName: property.roomName,
                                                              homeName: property.homeName,
                                                              valueKind: property.valueKind)
                                       }
                                   })
            }
    }

    /// `true` when the server and its adapter connection are up. `GET /health` is not part of the
    /// OpenAPI spec because the Docker healthcheck owns it, so this calls it directly.
    public func isHealthy() async throws -> Bool {
        let (_, response) = try await session.data(from: url.appending(path: "health"))
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    /// How completely the server read its stored config, from `GET /health`; `nil` when the answer carries none
    /// (an older server, or an answer that is not the server's).
    public func getConfigState() async throws -> ConfigState? {
        let (data, response) = try await session.data(from: url.appending(path: "health"))
        return try ConfigState.parse(status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data)
    }

    /// The adapter link and the status of every scheduled job, from `GET /status`. Not part of the OpenAPI spec (a Vapor
    /// route), so this calls it directly.
    public func getStatus() async throws -> ServerStatus {
        let (data, response) = try await session.data(from: url.appending(path: "status"))
        return try ServerStatus.decode(status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data)
    }

    /// The homes of the directory with their IANA time zone, from `GET /homes`.
    public func getHomes() async throws -> [HomeInfo] {
        try await client.getHomes().ok.body.json.compactMap { home in
            UUID(uuidString: home.id).map {
                HomeInfo(id: HomeID($0), name: home.name, timeZone: home.timeZone, location: home.location.map { Location(latitude: $0.latitude, longitude: $0.longitude) })
            }
        }
    }

    /// The locations of the homes, for sunrise and sunset: the homes `GET /homes` gives a location for.
    public func getHomeLocations() async throws -> [HomeLocation] {
        try await getHomes().compactMap { home in
            home.location.map { HomeLocation(home: HomeName(home.name), location: $0, timeZone: home.timeZone) }
        }
    }

    public func getRuns(automation name: String, startDate: Date? = nil, endDate: Date? = nil, limit: Int? = nil) async throws -> [AutomationRun] {
        let response = try await client.getAutomationRuns(path: .init(name: name),
                                                          query: .init(startDate: startDate, endDate: endDate, limit: limit))
        return try response.ok.body.json.map(AutomationRun.init)
    }

    public func getRecentRuns(since date: Date, limit: Int? = nil) async throws -> [AutomationRun] {
        let response = try await client.getRecentRuns(query: .init(since: date, limit: limit))
        return try response.ok.body.json.map(AutomationRun.init)
    }

    public func activate(automation name: String) async throws {
        let response = try await client.activateAutomation(path: .init(name: name))
        switch response {
        case .ok: return
        case .conflict: throw ServerClientError.configIncomplete
        case .serviceUnavailable: throw ServerClientError.busy
        case .undocumented(let status, _): throw ServerClientError(undocumentedStatus: status)
        }
    }

    public func deactivate(automation name: String) async throws {
        let response = try await client.deactivateAutomation(path: .init(name: name))
        switch response {
        case .ok: return
        case .conflict: throw ServerClientError.configIncomplete
        case .serviceUnavailable: throw ServerClientError.busy
        case .undocumented(let status, _): throw ServerClientError(undocumentedStatus: status)
        }
    }

    public func stop(automation name: String) async throws {
        let response = try await client.stopAutomation(path: .init(name: name))
        switch response {
        case .ok: return
        case .serviceUnavailable: throw ServerClientError.busy
        case .undocumented(let status, _): throw ServerClientError(undocumentedStatus: status)
        }
    }

    public func register(token: PushToken) async throws {
        let tokenType = Components.Schemas.PushDevice.TokenTypePayload.create(from: token.type)
        let body = Components.Schemas.PushDevice(deviceName: token.deviceName,
                                                 tokenString: token.tokenString,
                                                 tokenType: tokenType,
                                                 activityType: token.type.activityType)
        let response = try await client.registerPushDevice(.init(body: .json(body)))
        _ = try response.ok
    }

    /// The Live Activity of this update token ended on the device: the server stops sending to it.
    public func deleteLiveActivityToken(_ tokenString: String) async throws {
        _ = try await client.deleteLiveActivityUpdateToken(path: .init(tokenString: tokenString)).ok
    }

    /// The update tokens of the running activities of one type on this device: the server deletes the others of the
    /// device and type. An empty list deletes all of them. Returns the number of deleted tokens.
    @discardableResult
    public func syncLiveActivityTokens(deviceName: String, activityType: String, tokenStrings: [String]) async throws -> Int {
        let body = Components.Schemas.LiveActivityTokenSync(deviceName: deviceName, activityType: activityType, tokenStrings: tokenStrings)
        return try await client.syncLiveActivityUpdateTokens(.init(body: .json(body))).ok.body.json.deletedCount
    }

    /// The offenen Fenster as the server's Live Activity content state, in server order.
    public func getWindowContentState() async throws -> WindowContentState {
        let response = try await client.getWindowStates()
        let body = try response.ok.body.json
        let windows = try body.windowStates.map { state in
            WindowContentState.Window(id: state.id,
                                      name: state.name,
                                      room: state.room,
                                      opened: try Date(state.openedIsoTimeStamp, strategy: .iso8601),
                                      closeBy: try Date(state.closeByIsoTimeStamp, strategy: .iso8601),
                                      isOverdue: state.isOverdue)
        }
        return WindowContentState(windows: windows,
                                  openCount: body.openCount,
                                  overdueCount: body.overdueCount,
                                  outdoorTemperature: body.outdoorTemperature,
                                  staleDate: try body.staleDateIsoTimeStamp.map { try Date($0, strategy: .iso8601) })
    }

    /// All devices with battery, room, zones and the reachability the server derived.
    public func getDevices() async throws -> [DeviceListItem] {
        try await client.getDevices().ok.body.json.compactMap(DeviceListItem.init)
    }

    /// One device with the current values of its properties and its placements.
    public func getDevice(id: UUID) async throws -> DeviceDetail {
        let body = try await client.getDevice(path: .init(deviceId: id.uuidString)).ok.body.json
        guard let device = DeviceListItem(body.device) else { throw ServerClientError.unexpected(status: 0) }
        return DeviceDetail(
            device: device,
            properties: body.properties.compactMap { property in
                guard let functionId = UUID(uuidString: property.functionId) else { return nil }
                return DeviceProperty(functionId: functionId,
                                      functionName: property.functionName,
                                      functionKind: property.functionKind,
                                      valueKind: property.valueKind,
                                      value: property.value.map(Value.init),
                                      timestamp: property.timestamp)
            },
            placements: body.placements.compactMap { placement in
                guard let roomId = UUID(uuidString: placement.roomId) else { return nil }
                return DevicePlacementInfo(roomId: roomId, roomName: placement.roomName, from: placement.from, until: placement.until)
            }
        )
    }

    /// The fireplaces the configuration names, each with the room it stands in and its state (glossary: fireplace mode).
    public func getFireplaces() async throws -> [FireplaceInfo] {
        try await client.getFireplaces().ok.body.json.compactMap(FireplaceInfo.init)
    }

    /// Switches the fireplace of a room on or off through the general route `PUT /entities/state`; answers the state it
    /// will have. Asking for the state it already has changes nothing.
    public func setFireplace(room: RoomID, isOn: Bool) async throws -> FireplaceState {
        let key = try Components.Schemas.PropertyKey(PropertyKey(room: room, type: .fireplaceState))
        let response = try await client.setEntityState(body: .json(.init(key: key, value: .init(.bool(isOn)))))
        if case .serviceUnavailable = response { throw ServerClientError.busy }
        if case .undocumented(let status, _) = response { throw ServerClientError(undocumentedStatus: status) }
        return FireplaceState(try response.ok.body.json)
    }

    /// Answers "Ist der Kamin noch an?" for the fireplace of a room: `false` switches it off, `true` sets the next
    /// question ahead. The server ends the question's Live Activity on every device.
    public func answerFireplaceQuestion(room: RoomID, stillOn: Bool) async throws -> FireplaceState {
        let response = try await client.answerFireplaceQuestion(path: .init(roomId: room.raw.uuidString), body: .json(.init(stillOn: stillOn)))
        if case .serviceUnavailable = response { throw ServerClientError.busy }
        if case .undocumented(let status, _) = response { throw ServerClientError(undocumentedStatus: status) }
        return FireplaceState(try response.ok.body.json)
    }

    /// Dismisses the fireplace reminder ("Nein"): changes nothing and ends its Live Activity on every device.
    public func dismissFireplaceReminder(room: RoomID) async throws {
        let response = try await client.dismissFireplaceReminder(path: .init(roomId: room.raw.uuidString))
        if case .undocumented(let status, _) = response {
            throw ServerClientError(undocumentedStatus: status)
        }
        _ = try response.noContent
    }

    /// The level of a key as the spec names it; throws when the spec has no such level, instead of falling back to one.
    fileprivate static func apiLevel<Level: RawRepresentable>(_ level: PropertyOwner.Level) throws -> Level where Level.RawValue == String {
        guard let apiLevel = Level(rawValue: level.rawValue) else { throw InvalidResponseError(reason: "No such level: \(level)") }
        return apiLevel
    }

    private static func uuid(_ text: String) throws -> UUID {
        guard let id = UUID(uuidString: text) else { throw InvalidResponseError(reason: "No UUID: \(text)") }
        return id
    }

}

extension Components.Schemas.PropertyKey {
    init(_ key: PropertyKey) throws {
        self.init(level: try ServerClient.apiLevel(key.owner.level), id: key.owner.rawID.uuidString, characteristicType: key.type.rawValue)
    }
}

extension Components.Schemas.Value {
    init(_ value: Value) {
        switch value {
        case .bool(let bool): self = .case1(bool)
        case .number(let number): self = .case2(number)
        case .text(let text): self = .case3(text)
        }
    }
}

extension FireplaceState {
    /// The state after `PUT /entities/state` for the fireplace: on since the answer's timestamp, off for every
    /// other answer (also a value that is no boolean).
    init(_ answer: Components.Schemas.EntityState) {
        guard case .case1(true) = answer.value else {
            self = .off
            return
        }
        self.init(isOn: true, since: answer.timestamp)
    }

    /// Takes the question and the end the server named, so an app of another version shows when this server asks and ends.
    init(_ body: Components.Schemas.Fireplace) {
        self.init(isOn: body.isOn, since: body.since, asksAt: body.asksAt, isAsking: body.isAsking ?? false, endsAt: body.endsAt)
    }
}

extension Components.Schemas.PushDevice.TokenTypePayload {
    static func create(from type: PushToken.TokenType) -> Self {
        switch type {
        case .pushNotification:
            return .pushNotification
        case .liveActivityStart:
            return .liveActivityStart
        case .liveActivityUpdate:
            return .liveActivityUpdate
        }
    }
}

struct InvalidResponseError: Error {
    let reason: String
}

extension PropertyKey {
    /// `nil` for a characteristic type or level this client does not know yet.
    init?(_ payload: Components.Schemas.PropertyKey) {
        guard let level = PropertyOwner.Level(rawValue: payload.level.rawValue), let id = UUID(uuidString: payload.id),
              let type = CharacteristicsType(rawValue: payload.characteristicType) else { return nil }
        self.init(owner: PropertyOwner(level: level, id: id), type: type)
    }
}

extension FireplaceInfo {
    /// `nil` for a room id that is no UUID.
    init?(_ body: Components.Schemas.Fireplace) {
        guard let id = UUID(uuidString: body.roomId) else { return nil }
        self.init(roomID: RoomID(id), roomName: body.roomName, homeName: body.homeName, state: FireplaceState(body))
    }
}

extension AutomationRun {
    init(_ run: Components.Schemas.AutomationRun) throws {
        guard let id = UUID(uuidString: run.id),
              let kind = AutomationTrigger.Kind(rawValue: run.trigger.kind.rawValue),
              let outcome = Outcome(rawValue: run.outcome.rawValue) else {
            throw InvalidResponseError(reason: "Invalid automation run \(run.id)")
        }
        self.init(id: id,
                  automationName: run.automationName,
                  startedAt: run.startedAt,
                  endedAt: run.endedAt,
                  trigger: AutomationTrigger(kind: kind, key: run.trigger.key.flatMap(PropertyKey.init), summary: run.trigger.summary),
                  outcome: outcome,
                  errorDescription: run.errorDescription)
    }
}

extension Value {
    init(_ payload: Components.Schemas.Value) {
        switch payload {
        case .case1(let bool): self = .bool(bool)
        case .case2(let number): self = .number(number)
        case .case3(let text): self = .text(text)
        }
    }
}

/// Whether the server read its stored config completely; an incomplete read means it runs without some automations.
public struct ConfigState: Equatable, Sendable {
    public let isComplete: Bool
    public let skippedAutomations: Int

    public init(isComplete: Bool, skippedAutomations: Int) {
        self.isComplete = isComplete
        self.skippedAutomations = skippedAutomations
    }

    public static let complete = ConfigState(isComplete: true, skippedAutomations: 0)

    /// The server adds the fields to its 503 too, so an adapter outage does not hide an incomplete config.
    /// - Throws: When a healthy answer is not JSON of the shape the server sends.
    public static func parse(status: Int, data: Data) throws -> ConfigState? {
        struct Health: Decodable {
            let configComplete: Bool?
            let skippedAutomations: Int?
        }
        guard status == 200 || status == 503 else { return nil }
        let health: Health
        do {
            health = try JSONDecoder().decode(Health.self, from: data)
        } catch {
            // A 503 can come from a proxy in front of the server; only a 200 must be the server's own answer.
            if status == 200 { throw error }
            return nil
        }
        guard let isComplete = health.configComplete else { return nil }
        return ConfigState(isComplete: isComplete, skippedAutomations: health.skippedAutomations ?? 0)
    }
}

extension ServerStatus {
    /// The status out of the answer of `GET /status`; the dates are ISO 8601, with or without fractional seconds.
    /// - Throws: ``ServerClientError`` for a status other than 200, a decoding error for a body that is not the server's.
    public static func decode(status: Int, data: Data) throws -> ServerStatus {
        guard status == 200 else {
            throw status == 404 ? ServerClientError.notFound : ServerClientError.unexpected(status: status)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            let plain = Date.ISO8601FormatStyle()
            let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            if let date = try? fractional.parse(text) { return date }
            if let date = try? plain.parse(text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not an ISO 8601 date: \(text)"))
        }
        return try decoder.decode(ServerStatus.self, from: data)
    }
}

extension DeviceListItem {
    /// `nil` for an item whose ids do not parse.
    init?(_ item: Components.Schemas.DeviceListItem) {
        guard let id = UUID(uuidString: item.id), let homeId = UUID(uuidString: item.homeId) else { return nil }
        self.init(id: id,
                  name: item.name,
                  category: item.category,
                  functionKinds: item.functionKinds,
                  homeId: homeId,
                  homeName: item.homeName,
                  roomId: item.roomId.flatMap(UUID.init(uuidString:)),
                  roomName: item.roomName,
                  zoneNames: item.zoneNames,
                  hasBattery: item.hasBattery,
                  batteryLevel: item.batteryLevel,
                  isReachable: item.isReachable,
                  lastSeen: item.lastSeen)
    }
}

/// Two things the generated client does not do: it remembers the `X-API-Version` of the newest response, and it sends and
/// reads the `ETag` of `GET /heating/rooms` as plain HTTP headers (the generator percent-encodes declared header values).
final class ClientHooks: ClientMiddleware, Sendable {
    private let stored = Mutex<Int?>(nil)

    /// The conditional request of the `GET /heating/rooms` call running in this task. A task local, so overlapping calls each
    /// have their own and the middleware reads and writes the one of its own call.
    @TaskLocal static var conditional: ConditionalRequest?

    var value: Int? { stored.withLock { $0 } }

    func intercept(_ request: HTTPRequest,
                   body: HTTPBody?,
                   baseURL: URL,
                   operationID: String,
                   next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)) async throws -> (HTTPResponse, HTTPBody?) {
        var request = request
        let isRooms = operationID == "getHeatingRooms"
        let conditional = isRooms ? Self.conditional : nil
        if let tag = conditional?.send { request.headerFields[.ifNoneMatch] = tag }
        let (response, responseBody) = try await next(request, body, baseURL)
        conditional?.received = response.headerFields[.eTag]
        if let name = HTTPField.Name("X-API-Version"), let header = response.headerFields[name], let version = Int(header) {
            stored.withLock { $0 = version }
        }
        return (response, responseBody)
    }
}

/// The `ETag` one call of `GET /heating/rooms` sends and the one it gets back.
final class ConditionalRequest: Sendable {
    let send: String?
    private let answer = Mutex<String?>(nil)

    init(send: String?) { self.send = send }

    var received: String? {
        get { answer.withLock { $0 } }
        set { answer.withLock { $0 = newValue } }
    }
}

/// Writes dates with fractional seconds (a history needs them to order changes inside one second) and reads both forms.
struct FractionalDateTranscoder: DateTranscoder {
    func encode(_ date: Date) throws -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    func decode(_ dateString: String) throws -> Date {
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(dateString) { return date }
        return try Date.ISO8601FormatStyle().parse(dateString)
    }
}

/// A home of the directory, as `GET /homes` names it.
public struct HomeInfo: Sendable, Equatable {
    public let id: HomeID
    public let name: String
    /// An IANA time zone name.
    public let timeZone: String
    public let location: Location?

    public init(id: HomeID, name: String, timeZone: String, location: Location? = nil) {
        self.id = id
        self.name = name
        self.timeZone = timeZone
        self.location = location
    }
}
