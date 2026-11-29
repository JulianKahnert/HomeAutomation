//
//  HomeAutomationConfigService.swift
//  HomeAutomationServer
//
//  Created by Julian Kahnert on 14.02.25.
//

import Fluent
import Foundation
import HAApplicationLayer
import HAImplementations
import HAModels
import Logging
import Shared

/// Holds the location and stores the configuration; the automations themselves live in the `AutomationService`.
actor HomeAutomationConfigService: Log, AutomationRepository, LocationProviding {
    static let defaultLocation = Location(latitude: 53.14194, longitude: 8.21292)
    // TODO: remove the one-time import one release after the config moved into the database
    private static let legacyFileURL = URL(fileURLWithPath: "/tmp/HomeAutomation-config.json")

    private(set) var location: Location
    /// What reading the stored config found; `/health` shows it.
    private(set) var readReport: ConfigReadReport
    var currentLocation: Location { location }
    private let persist: @Sendable (Data) async throws -> Void

    struct WriteRefused: Error {}

    func ensureSavable() async throws {
        guard readReport.isComplete else { throw CoreCommandError.storedConfigIncomplete }
    }

    init(location: Location, readReport: ConfigReadReport = ConfigReadReport(), persist: @escaping @Sendable (Data) async throws -> Void) {
        self.location = location
        self.readReport = readReport
        self.persist = persist
    }

    /// Saves are serialized by the `AutomationService`, which hands them over in the order of the changes.
    ///
    /// A config that was read only in part (or with duplicate names, or not at all) is not written back, as that would
    /// drop what could not be read. A deploy hands over a location and replaces the whole config, which ends the refusal.
    func save(_ automations: [any Automatable], location newLocation: Location?) async throws {
        guard readReport.isComplete || newLocation != nil else {
            log.error("Not storing the config: the stored one was not read completely, deploy a config to replace it")
            throw WriteRefused()
        }
        let previousLocation = location
        if let newLocation { location = newLocation }
        let configDto = ConfigDTO(location: location, automations: automations.map(AnyAutomation.create(from:)))
        do {
            try await persist(try JSONEncoder().encode(configDto))
        } catch {
            location = previousLocation
            throw error
        }
        readReport = ConfigReadReport()
    }

    struct Loaded {
        let service: HomeAutomationConfigService
        let automations: [any Automatable]
        let report: ConfigReadReport
    }

    /// - Parameter database: Resolved per query, so saves are not tied to one event loop's pool.
    static func load(from database: @escaping @Sendable () -> any Database) async -> Loaded {
        let persist: @Sendable (Data) async throws -> Void = { try await ConfigItem.save(json: $0, on: database()) }
        do {
            if try await ConfigItem.loadJSON(on: database()) == nil, FileManager.default.fileExists(atPath: legacyFileURL.path) {
                log.notice("Importing legacy config file into the database")
                try await persist(try Data(contentsOf: legacyFileURL))
            }
            return decode(try await ConfigItem.loadJSON(on: database()), persist: persist, logger: log)
        } catch {
            log.critical("Failed to load config - falling back to default config: \(error)")
            return Loaded(service: Self(location: defaultLocation, readReport: .unreadable, persist: persist), automations: [], report: .unreadable)
        }
    }

    /// The one place that decodes the stored config and falls back to the default location. One automation that cannot
    /// be decoded is skipped and logged as critical (with a push), the others run. Duplicate names are logged as
    /// critical by the `AutomationService`, which keeps the first of each.
    static func decode(_ json: Data?, persist: @escaping @Sendable (Data) async throws -> Void, logger: Logger) -> Loaded {
        guard let json else {
            return Loaded(service: Self(location: defaultLocation, persist: persist), automations: [], report: ConfigReadReport())
        }
        do {
            let stored = try JSONDecoder().decode(LossyConfig.self, from: json)
            for skipped in stored.report.skippedAutomations {
                let metadata: Logger.Metadata = ["type": "\(skipped.type)", "automation": "\(skipped.name)"]
                logger.critical("Skipping an automation of the stored config that cannot be decoded", metadata: metadata)
            }
            return Loaded(service: Self(location: stored.config.location, readReport: stored.report, persist: persist),
                          automations: stored.config.automations.map(\.automation), report: stored.report)
        } catch {
            logger.critical("Failed to decode the stored config - falling back to default config: \(error)")
            return Loaded(service: Self(location: defaultLocation, readReport: .unreadable, persist: persist), automations: [], report: .unreadable)
        }
    }
}
