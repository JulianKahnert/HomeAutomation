//
//  HomeAutomationConfigServiceTests.swift
//  HomeAutomation
//

import Foundation
import HAImplementations
import HAModels
import Logging
@testable import ServerKit
import Synchronization
import Testing

struct HomeAutomationConfigServiceTests {
    @Test func savingStoresTheLocationsWithTheAutomationsAndTheirActiveState() async throws {
        let persisted = Mutex<Data?>(nil)
        let service = HomeAutomationConfigService(
            homes: [HomeLocation(home: "Zuhause", location: Location(latitude: 1, longitude: 2))],
            persist: { data in persisted.withLock { $0 = data } }
        )
        var maintenance = MaintenanceAutomation("Maintenance", at: Time(hour: 3, minute: 0))
        maintenance.isActive = false

        try await service.save([maintenance], homes: nil)

        let data = try #require(persisted.withLock { $0 })
        let config = try JSONDecoder().decode(ConfigDTO.self, from: data)
        #expect(config.homes.first?.location.latitude == 1)
        #expect(config.automations.map(\.automation.isActive) == [false])
    }

    @Test func aDeployedLocationOfAHomeIsStoredWithTheAutomationsOfTheSameSave() async throws {
        let persisted = Mutex<Data?>(nil)
        let service = HomeAutomationConfigService(
            homes: [HomeLocation(home: "Zuhause", location: Location(latitude: 1, longitude: 2))],
            persist: { data in persisted.withLock { $0 = data } }
        )

        try await service.save([MaintenanceAutomation("Maintenance", at: Time(hour: 3, minute: 0))],
                               homes: [HomeLocation(home: "Zuhause", location: Location(latitude: 5, longitude: 6))])

        let config = try JSONDecoder().decode(ConfigDTO.self, from: try #require(persisted.withLock { $0 }))
        #expect(config.homes.first?.location.latitude == 5)
        #expect(await service.location(of: "Zuhause")?.latitude == 5)
    }

    // MARK: - decoding the stored config

    private func storedJSON(_ automations: [any Automatable], breaking brokenNames: Set<String> = []) throws -> Data {
        let data = try JSONEncoder().encode(ConfigDTO(automations: automations.map(AnyAutomation.create(from:))))
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let entries = try #require(object["automations"] as? [[String: Any]])
        object["automations"] = entries.map { entry -> [String: Any] in
            guard let type = entry.keys.first, var payload = entry[type] as? [String: Any], var fields = payload["_0"] as? [String: Any],
                  let name = fields["name"] as? String, brokenNames.contains(name) else { return entry }
            fields["time"] = "not a time"
            fields["windowContact"] = "gone"
            payload["_0"] = fields
            return [type: payload]
        }
        return try JSONSerialization.data(withJSONObject: object)
    }

    private func decode(_ json: Data?, logger: Logger) -> HomeAutomationConfigService.LoadedConfig {
        HomeAutomationConfigService.decode(json, persist: { _ in }, logger: logger)
    }

    @Test func oneUnreadableAutomationIsSkippedAndLoggedAsCriticalWithTypeAndName() async throws {
        let handler = RecordingLogHandler()
        let json = try storedJSON([MaintenanceAutomation("Good", at: Time(hour: 3, minute: 0)),
                                   MaintenanceAutomation("Broken", at: Time(hour: 4, minute: 0)),
                                   MaintenanceAutomation("AlsoGood", at: Time(hour: 5, minute: 0))], breaking: ["Broken"])

        let loaded = decode(json, logger: Logger(label: "test", factory: { _ in handler }))

        #expect(loaded.automations.map(\.name) == ["Good", "AlsoGood"])
                #expect(loaded.report.skippedAutomations == [SkippedAutomation(type: "maintenanceAutomation", name: "Broken")])
        let critical = handler.recorded.filter { $0.level == .critical }
        #expect(critical.count == 1)
        #expect(critical.first?.metadata["type"] == "maintenanceAutomation")
        #expect(critical.first?.metadata["automation"] == "Broken")
    }

    /// The hard cut (ticket 006): the server reads the new format only and has no code that translates the old one.
    @Test func aWindowOfTheOldFormatIsSkippedAndNotTranslated() throws {
        let window = WindowOpen("old-window", windowContact: WindowContactSensor(query: .init(home: "Zuhause", room: "Küche", device: "Fenster")))
        let current = try storedJSON([window, MaintenanceAutomation("Good", at: Time(hour: 3, minute: 0))])
        // what an old config had: the contact named by an entity id
        let old = Data(utf8Text(current).replacingOccurrences(of: "contactSensorQuery", with: "contactSensorId").utf8)
        let handler = RecordingLogHandler()

        let loaded = decode(old, logger: Logger(label: "test", factory: { _ in handler }))

        #expect(loaded.automations.map(\.name) == ["Good"])
        #expect(loaded.report.skippedAutomations.map(\.name) == ["old-window"])
        #expect(handler.recorded.filter { $0.level == .critical }.count == 1)
    }

    @Test func aWholeUnreadableConfigIsLoggedAsCritical() {
        let handler = RecordingLogHandler()

        let loaded = decode(Data("{\"nonsense\": true}".utf8), logger: Logger(label: "test", factory: { _ in handler }))

        #expect(loaded.automations.isEmpty)
        #expect(!loaded.report.isReadable)
        #expect(handler.recorded.map(\.level) == [.critical])
    }

    @Test func aCompleteConfigIsReportedAsComplete() throws {
        let loaded = decode(try storedJSON([MaintenanceAutomation("Good", at: Time(hour: 3, minute: 0))]), logger: Logger(label: "test", factory: { _ in RecordingLogHandler() }))

        #expect(loaded.report.isComplete)
        #expect(loaded.automations.count == 1)
    }

    @Test func aPartlyReadConfigIsNotWrittenBack() async throws {
        let persisted = Mutex<Int>(0)
        let json = try storedJSON([MaintenanceAutomation("Good", at: Time(hour: 3, minute: 0)), MaintenanceAutomation("Broken", at: Time(hour: 4, minute: 0))], breaking: ["Broken"])
        let loaded = HomeAutomationConfigService.decode(json, persist: { _ in persisted.withLock { $0 += 1 } }, logger: Logger(label: "test", factory: { _ in RecordingLogHandler() }))

        await #expect(throws: HomeAutomationConfigService.WriteRefused.self) {
            try await loaded.service.save(loaded.automations, homes: nil)
        }
        #expect(persisted.withLock { $0 } == 0)
    }

    @Test func aConfigWithDuplicateNamesIsNotWrittenBack() async throws {
        let persisted = Mutex<Int>(0)
        let json = try storedJSON([MaintenanceAutomation("Same", at: Time(hour: 3, minute: 0)), MaintenanceAutomation("Same", at: Time(hour: 4, minute: 0))])
        let loaded = HomeAutomationConfigService.decode(json, persist: { _ in persisted.withLock { $0 += 1 } }, logger: Logger(label: "test", factory: { _ in RecordingLogHandler() }))

        #expect(loaded.report.duplicateNames == ["Same"])
        await #expect(throws: HomeAutomationConfigService.WriteRefused.self) {
            try await loaded.service.save(loaded.automations, homes: nil)
        }
        #expect(persisted.withLock { $0 } == 0)
    }

    @Test func aDeployReplacesAPartlyReadConfigAndEndsTheRefusal() async throws {
        let persisted = Mutex<Int>(0)
        let json = try storedJSON([MaintenanceAutomation("Broken", at: Time(hour: 4, minute: 0))], breaking: ["Broken"])
        let loaded = HomeAutomationConfigService.decode(json, persist: { _ in persisted.withLock { $0 += 1 } }, logger: Logger(label: "test", factory: { _ in RecordingLogHandler() }))
        let fresh = [MaintenanceAutomation("Fresh", at: Time(hour: 3, minute: 0))]

        try await loaded.service.save(fresh, homes: [])
        try await loaded.service.save(fresh, homes: nil)

        #expect(persisted.withLock { $0 } == 2)
        #expect(await loaded.service.readReport.isComplete)
    }
}

/// Keeps every log line a logger wrote, so a test can read them.
private final class RecordingLogHandler: LogHandler, @unchecked Sendable {
    struct Line: Sendable {
        let level: Logger.Level
        let message: String
        let metadata: Logger.Metadata
    }

    private let lines = Mutex<[Line]>([])
    var metadata = Logger.Metadata()
    var logLevel = Logger.Level.trace

    var recorded: [Line] { lines.withLock { $0 } }

    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    func log(event: LogEvent) {
        let merged = metadata.merging(event.metadata ?? [:]) { _, new in new }
        lines.withLock { $0.append(Line(level: event.level, message: "\(event.message)", metadata: merged)) }
    }
}
