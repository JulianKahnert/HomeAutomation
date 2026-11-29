//
//  HomeAutomationConfigServiceTests.swift
//  HomeAutomation
//

import Foundation
import HAImplementations
import HAModels
import Logging
@testable import Server
import Synchronization
import Testing

struct HomeAutomationConfigServiceTests {
    @Test func savingStoresTheLocationWithTheAutomationsAndTheirActiveState() async throws {
        let persisted = Mutex<Data?>(nil)
        let service = HomeAutomationConfigService(
            location: Location(latitude: 1, longitude: 2),
            persist: { data in persisted.withLock { $0 = data } }
        )
        var maintenance = MaintenanceAutomation("Maintenance", at: Time(hour: 3, minute: 0))
        maintenance.isActive = false

        try await service.save([maintenance], location: nil)

        let data = try #require(persisted.withLock { $0 })
        let config = try JSONDecoder().decode(ConfigDTO.self, from: data)
        #expect(config.location.latitude == 1)
        #expect(config.automations.map(\.automation.isActive) == [false])
    }

    @Test func aDeployedLocationIsStoredWithTheAutomationsOfTheSameSave() async throws {
        let persisted = Mutex<Data?>(nil)
        let service = HomeAutomationConfigService(
            location: Location(latitude: 1, longitude: 2),
            persist: { data in persisted.withLock { $0 = data } }
        )

        try await service.save([MaintenanceAutomation("Maintenance", at: Time(hour: 3, minute: 0))], location: Location(latitude: 5, longitude: 6))

        let config = try JSONDecoder().decode(ConfigDTO.self, from: try #require(persisted.withLock { $0 }))
        #expect(config.location.latitude == 5)
        #expect(await service.location.latitude == 5)
    }

    // MARK: - decoding the stored config

    private func storedJSON(_ automations: [any Automatable], breaking brokenNames: Set<String> = [], location: Location = Location(latitude: 1, longitude: 2)) throws -> Data {
        let data = try JSONEncoder().encode(ConfigDTO(location: location, automations: automations.map(AnyAutomation.create(from:))))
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
        #expect(await loaded.service.location.latitude == 1)
        #expect(loaded.report.skippedAutomations == [SkippedAutomation(type: "maintenanceAutomation", name: "Broken")])
        let critical = handler.recorded.filter { $0.level == .critical }
        #expect(critical.count == 1)
        #expect(critical.first?.metadata["type"] == "maintenanceAutomation")
        #expect(critical.first?.metadata["automation"] == "Broken")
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
            try await loaded.service.save(loaded.automations, location: nil)
        }
        #expect(persisted.withLock { $0 } == 0)
    }

    @Test func aConfigWithDuplicateNamesIsNotWrittenBack() async throws {
        let persisted = Mutex<Int>(0)
        let json = try storedJSON([MaintenanceAutomation("Same", at: Time(hour: 3, minute: 0)), MaintenanceAutomation("Same", at: Time(hour: 4, minute: 0))])
        let loaded = HomeAutomationConfigService.decode(json, persist: { _ in persisted.withLock { $0 += 1 } }, logger: Logger(label: "test", factory: { _ in RecordingLogHandler() }))

        #expect(loaded.report.duplicateNames == ["Same"])
        await #expect(throws: HomeAutomationConfigService.WriteRefused.self) {
            try await loaded.service.save(loaded.automations, location: nil)
        }
        #expect(persisted.withLock { $0 } == 0)
    }

    @Test func aDeployReplacesAPartlyReadConfigAndEndsTheRefusal() async throws {
        let persisted = Mutex<Int>(0)
        let json = try storedJSON([MaintenanceAutomation("Broken", at: Time(hour: 4, minute: 0))], breaking: ["Broken"])
        let loaded = HomeAutomationConfigService.decode(json, persist: { _ in persisted.withLock { $0 += 1 } }, logger: Logger(label: "test", factory: { _ in RecordingLogHandler() }))
        let fresh = [MaintenanceAutomation("Fresh", at: Time(hour: 3, minute: 0))]

        try await loaded.service.save(fresh, location: Location(latitude: 5, longitude: 6))
        try await loaded.service.save(fresh, location: nil)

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
