//
//  ServerClientDependency.swift
//  ControllerFeatures
//
//  Dependency wrapper for Server OpenAPI client
//

import Dependencies
import DependenciesMacros
import Foundation
import HAModels
import ServerClient
import Sharing

// MARK: - ServerClient Dependency

@DependencyClient
struct ServerClientDependency: Sendable {
    /// Get all automations from the server
    var getAutomations: @Sendable () async throws -> [AutomationInfo]

    /// Activate an automation by name
    var activate: @Sendable (_ name: String) async throws -> Void

    /// Deactivate an automation by name
    var deactivate: @Sendable (_ name: String) async throws -> Void

    /// Stop an automation by name
    var stop: @Sendable (_ name: String) async throws -> Void

    /// `true` when the server reaches its adapter
    var isHealthy: @Sendable () async throws -> Bool

    /// How completely the server read its stored config; `nil` when unknown
    var configState: @Sendable () async throws -> ConfigState?

    /// The adapter link and the status of every scheduled job (`GET /status`)
    var getStatus: @Sendable () async throws -> ServerStatus

    /// Runs of one automation, newest first
    var getRuns: @Sendable (_ automation: String, _ startDate: Date?, _ endDate: Date?, _ limit: Int?) async throws -> [AutomationRun]

    /// Runs of all automations since a date, newest first
    var getRecentRuns: @Sendable (_ since: Date, _ limit: Int?) async throws -> [AutomationRun]

    /// Get the offenen Fenster as the server's Live Activity content state, in server order
    var getWindowContentState: @Sendable () async throws -> WindowContentState

    /// Register device for push notifications
    var registerDevice: @Sendable (_ token: PushToken) async throws -> Void

    /// Tell the server that the Live Activity of this update token ended, so it stops sending to it
    var deleteLiveActivityToken: @Sendable (_ tokenString: String) async throws -> Void

    /// Report the update tokens of the running Live Activities of one type, so the server deletes the stale ones of this device
    var syncLiveActivityTokens: @Sendable (_ deviceName: String, _ activityType: String, _ tokenStrings: [String]) async throws -> Void

    /// Get entity history with optional time range and pagination
    var getEntityHistory: @Sendable (
        _ key: PropertyKey,
        _ start: Date,
        _ end: Date?,
        _ cursor: String?,
        _ limit: Int,
        _ includePrevious: Bool
    ) async throws -> EntityHistoryResponse

    /// The overview of all heating rooms: actual, plan target and source per room. Built in the app from the generic reads (the shared `HAModels` builders).
    var getHeatingOverview: @Sendable () async throws -> HeatingOverview

    /// The time grid of one heating room for a range, built in the app from the generic reads.
    var getHeatingRoom: @Sendable (_ roomID: RoomID, _ range: HeatingRange) async throws -> HeatingRoomDetail

    /// The energy and heat pump part of the dashboard, built in the app from the generic reads. Reads months of meter history.
    var getEnergyDashboard: @Sendable () async throws -> EnergyDashboard

    /// The fireplaces the configuration names, each with its room and state
    var getFireplaces: @Sendable () async throws -> [FireplaceInfo]

    /// Switches the fireplace of a room on or off; answers the state it will have
    var setFireplace: @Sendable (_ room: RoomID, _ isOn: Bool) async throws -> FireplaceState

    /// Answers "Ist der Kamin noch an?" for the fireplace of a room; answers the state it will have
    var answerFireplaceQuestion: @Sendable (_ room: RoomID, _ stillOn: Bool) async throws -> FireplaceState

    /// Dismisses the fireplace reminder of a room; the server ends its Live Activity on every device
    var dismissFireplaceReminder: @Sendable (_ room: RoomID) async throws -> Void

    /// The locations of the homes, used for sunrise and sunset
    var getHomeLocations: @Sendable () async throws -> [HomeLocation]

    /// All devices with battery, room, zones and the reachability the server derived
    var getDevices: @Sendable () async throws -> [DeviceListItem]

    /// One device with its current properties and placements
    var getDevice: @Sendable (_ id: UUID) async throws -> DeviceDetail

    /// The device and function behind an entity key of an automation; `nil` when the server knows none

    /// History of one property over its function (value kind = raw characteristic type), newest first
    var getFunctionHistory: @Sendable (
        _ functionId: UUID,
        _ valueKind: String,
        _ start: Date,
        _ end: Date?,
        _ cursor: String?,
        _ limit: Int,
        _ includePrevious: Bool
    ) async throws -> EntityHistoryResponse
}

// MARK: - Dependency Key Implementation

extension ServerClientDependency: TestDependencyKey {
    /// Every endpoint is unimplemented: a test fails on a call it did not override.
    static let testValue = Self()

    static let previewValue = Self(
        getAutomations: {
            [
                AutomationInfo(name: "Hallway Night Light", isActive: true, isRunning: true, type: "MotionAtNight", lastRun: previewRuns[0]),
                AutomationInfo(name: "Evening Lights", isActive: true, isRunning: false, type: "Turn", lastRun: previewRuns[1]),
                AutomationInfo(name: "Vacation Mode", isActive: false, isRunning: false, type: "TriggerScene")
            ]
        },
        activate: { _ in },
        deactivate: { _ in },
        stop: { _ in },
        isHealthy: { true },
        configState: { .complete },
        getStatus: { StatusPreviewData.status },
        getRuns: { name, _, _, _ in previewRuns.filter { $0.automationName == name } },
        getRecentRuns: { _, _ in previewRuns },
        getWindowContentState: {
            let opened = Date().addingTimeInterval(-3600)
            return WindowContentState(sortedWindows: [
                WindowContentState.Window(
                    id: WindowContentState.Window.id(room: "Living Room", name: "Window"),
                    name: "Window",
                    room: "Living Room",
                    opened: opened,
                    closeBy: opened.addingTimeInterval(7200),
                    isOverdue: false
                )
            ])
        },
        registerDevice: { _ in },
        deleteLiveActivityToken: { _ in },
        syncLiveActivityTokens: { _, _, _ in },
        getEntityHistory: { key, _, _, _, _, _ in
            // Generate realistic data based on entity type
            let items: [EntityHistoryItem]

            if key.type == .lightSensor {
                // Realistic lux values for a 24-hour period (daytime cycle)
                let now = Date()
                items = [
                    // Night (0:00 - 5:00) - very low light
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 0 * 3600), valueKind: "lightSensor", value: .number(0.5)),
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 1 * 3600), valueKind: "lightSensor", value: .number(0.3)),
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 2 * 3600), valueKind: "lightSensor", value: .number(0.2)),
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 3 * 3600), valueKind: "lightSensor", value: .number(0.1)),
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 4 * 3600), valueKind: "lightSensor", value: .number(0.2)),
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 5 * 3600), valueKind: "lightSensor", value: .number(1.0)),

                    // Sunrise (6:00 - 8:00) - rapidly increasing
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 6 * 3600), valueKind: "lightSensor", value: .number(50)),
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 7 * 3600), valueKind: "lightSensor", value: .number(250)),
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 8 * 3600), valueKind: "lightSensor", value: .number(800)),

                    // Morning (9:00 - 11:00) - bright increasing
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 9 * 3600), valueKind: "lightSensor", value: .number(2500)),
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 10 * 3600), valueKind: "lightSensor", value: .number(5500)),
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 11 * 3600), valueKind: "lightSensor", value: .number(8000)),

                    // Midday (12:00 - 14:00) - peak brightness
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 12 * 3600), valueKind: "lightSensor", value: .number(12000)),
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 13 * 3600), valueKind: "lightSensor", value: .number(15000)),
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 14 * 3600), valueKind: "lightSensor", value: .number(13500)),

                    // Afternoon (15:00 - 17:00) - decreasing
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 15 * 3600), valueKind: "lightSensor", value: .number(9000)),
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 16 * 3600), valueKind: "lightSensor", value: .number(4500)),
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 17 * 3600), valueKind: "lightSensor", value: .number(1800)),

                    // Sunset (18:00 - 20:00) - rapidly decreasing
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 18 * 3600), valueKind: "lightSensor", value: .number(450)),
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 19 * 3600), valueKind: "lightSensor", value: .number(85)),
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 20 * 3600), valueKind: "lightSensor", value: .number(12)),

                    // Evening (21:00 - 23:00) - low light
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 21 * 3600), valueKind: "lightSensor", value: .number(3.5)),
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 22 * 3600), valueKind: "lightSensor", value: .number(1.2)),
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 23 * 3600), valueKind: "lightSensor", value: .number(0.8))
                ]
            } else if key.type == .batterySensor {
                // Realistic battery percentage values (slowly decreasing)
                let now = Date()
                items = [
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 0 * 3600), valueKind: "batterySensor", value: .number(95)),
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 6 * 3600), valueKind: "batterySensor", value: .number(89)),
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 12 * 3600), valueKind: "batterySensor", value: .number(83)),
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 18 * 3600), valueKind: "batterySensor", value: .number(76)),
                    EntityHistoryItem(timestamp: now.addingTimeInterval(-86400 + 24 * 3600), valueKind: "batterySensor", value: .number(71))
                ]
            } else {
                // Boolean sensor (motion, contact, etc.)
                items = [
                    EntityHistoryItem(timestamp: Date().addingTimeInterval(-3600), valueKind: "switcher", value: .bool(true)),
                    EntityHistoryItem(timestamp: Date().addingTimeInterval(-7200), valueKind: "switcher", value: .bool(false))
                ]
            }

            return EntityHistoryResponse(items: items, nextCursor: nil)
        },
        getHeatingOverview: { HeatingOverview(rooms: HeatingPreviewData.overviewRooms) },
        getHeatingRoom: { roomID, range in
            HeatingPreviewData.rooms.first { $0.roomID == roomID }?.detail(range) ?? HeatingPreviewData.rooms[0].detail(range)
        },
        getEnergyDashboard: { DashboardPreviewData.energy },
        getFireplaces: { [FireplaceInfo(roomID: HeatingPreviewData.livingRoomID, roomName: "Wohnzimmer", homeName: "Zuhause", state: .off)] },
        setFireplace: { _, isOn in isOn ? FireplaceState(isOn: true, since: Date()) : .off },
        answerFireplaceQuestion: { _, stillOn in stillOn ? FireplaceState(isOn: true, since: Date()) : .off },
        dismissFireplaceReminder: { _ in },
        getHomeLocations: { [HomeLocation(home: "Zuhause", location: Location(latitude: 52.5, longitude: 13.4))] },
        getDevices: { DevicePreviewData.devices },
        getDevice: { id in DevicePreviewData.detail(id) },
        getFunctionHistory: { _, valueKind, _, _, _, _, _ in
            let now = Date()
            let items = (0..<30).map { day in
                EntityHistoryItem(timestamp: now.addingTimeInterval(Double(-day) * 86400), valueKind: valueKind, value: .number(Double(90 - day)))
            }
            return EntityHistoryResponse(items: items, nextCursor: nil)
        }
    )

    private static let previewRuns = [
        AutomationRun(
            automationName: "Hallway Night Light",
            startedAt: Date().addingTimeInterval(-120),
            trigger: AutomationTrigger(kind: .entityChange, key: nil, summary: "Motion · Eve Motion (Hallway)"),
            outcome: .running
        ),
        AutomationRun(
            automationName: "Evening Lights",
            startedAt: Date().addingTimeInterval(-3600),
            endedAt: Date().addingTimeInterval(-3590),
            trigger: AutomationTrigger(kind: .sunset, key: nil, summary: "Sunset"),
            outcome: .failed,
            errorDescription: "Ceiling Light (Living Room) not reachable"
        )
    ]
}

extension ServerClientDependency: DependencyKey {

    private static let cache = ServerClientCache()

    /// The one client of the app; built anew only when the server address or the token changed.
    static var client: ServerClient {
        @Shared(.serverURL) var serverURL
        @Shared(.authToken) var authToken
        return cache.client(url: serverURL, authToken: authToken)
    }

    /// Live implementation will be provided when Xcode project is integrated
    /// with the OpenAPI generated client
    static let liveValue = Self(
        getAutomations: {
            try await client.getAutomations()
        },
        activate: { name in
            try await client.activate(automation: name)
        },
        deactivate: { name in
             try await client.deactivate(automation: name)
        },
        stop: { name in
             try await client.stop(automation: name)
        },
        isHealthy: {
            try await client.isHealthy()
        },
        configState: {
            try await client.getConfigState()
        },
        getStatus: {
            try await client.getStatus()
        },
        getRuns: { name, startDate, endDate, limit in
            try await client.getRuns(automation: name, startDate: startDate, endDate: endDate, limit: limit)
        },
        getRecentRuns: { since, limit in
            try await client.getRecentRuns(since: since, limit: limit)
        },
        getWindowContentState: {
            try await client.getWindowContentState()
        },
        registerDevice: { token in
            try await client.register(token: token)
        },
        deleteLiveActivityToken: { tokenString in
            try await client.deleteLiveActivityToken(tokenString)
        },
        syncLiveActivityTokens: { deviceName, activityType, tokenStrings in
            try await client.syncLiveActivityTokens(deviceName: deviceName, activityType: activityType, tokenStrings: tokenStrings)
        },
        getEntityHistory: { key, start, end, cursor, limit, includePrevious in
            try await client.getHistory(key: key, start: start, end: end, cursor: cursor, limit: limit, includePrevious: includePrevious)
        },
        getHeatingOverview: {
            try await client.getHeatingOverview()
        },
        getHeatingRoom: { roomID, range in
            try await client.getHeatingRoom(roomID: roomID, range: range)
        },
        getEnergyDashboard: {
            try await client.getEnergyDashboard()
        },
        getFireplaces: {
            try await client.getFireplaces()
        },
        setFireplace: { room, isOn in
            try await client.setFireplace(room: room, isOn: isOn)
        },
        answerFireplaceQuestion: { room, stillOn in
            try await client.answerFireplaceQuestion(room: room, stillOn: stillOn)
        },
        dismissFireplaceReminder: { room in
            try await client.dismissFireplaceReminder(room: room)
        },
        getHomeLocations: {
            try await client.getHomeLocations()
        },
        getDevices: {
            try await client.getDevices()
        },
        getDevice: { id in
            try await client.getDevice(id: id)
        },
        getFunctionHistory: { functionId, valueKind, start, end, cursor, limit, includePrevious in
            try await client.getFunctionHistory(functionId: functionId,
                                                valueKind: valueKind,
                                                start: start,
                                                end: end,
                                                cursor: cursor,
                                                limit: limit,
                                                includePrevious: includePrevious)
        }
    )
}

// MARK: - DependencyValues Extension

extension DependencyValues {
    var serverClient: ServerClientDependency {
        get { self[ServerClientDependency.self] }
        set { self[ServerClientDependency.self] = newValue }
    }
}
