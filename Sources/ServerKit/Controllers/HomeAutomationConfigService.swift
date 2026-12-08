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

/// Holds the locations of the homes and stores the configuration; the automations themselves live in the `AutomationService`.
actor HomeAutomationConfigService: Log, AutomationRepository, LocationProviding {
    // Remove the one-time import one release after the config moved into the database
    private static let legacyFileURL = URL(fileURLWithPath: "/tmp/HomeAutomation-config.json")

    private(set) var homes: [HomeLocation]
    /// What reading the stored config found; `/health` shows it.
    private(set) var readReport: ConfigReadReport

    func location(of home: HomeName) async -> Location? {
        homes.first { $0.home == home }?.location
    }
    private let persist: @Sendable (Data) async throws -> Void

    struct WriteRefused: Error {}

    func ensureSavable() async throws {
        guard readReport.isComplete else { throw CoreCommandError.storedConfigIncomplete }
    }

    init(homes: [HomeLocation] = [], readReport: ConfigReadReport = ConfigReadReport(), persist: @escaping @Sendable (Data) async throws -> Void) {
        self.homes = homes
        self.readReport = readReport
        self.persist = persist
    }

    /// Saves are serialized by the `AutomationService`, which hands them over in the order of the changes.
    ///
    /// A config that was read only in part (or with duplicate names, or not at all) is not written back, as that would
    /// drop what could not be read. A deploy hands over the homes and replaces the whole config, which ends the refusal.
    func save(_ automations: [any Automatable], homes newHomes: [HomeLocation]?) async throws {
        guard readReport.isComplete || newHomes != nil else {
            log.error("Not storing the config: the stored one was not read completely, deploy a config to replace it")
            throw WriteRefused()
        }
        let previousHomes = homes
        if let newHomes { homes = newHomes }
        let configDto = ConfigDTO(homes: homes, automations: automations.map(AnyAutomation.create(from:)))
        do {
            try await persist(try JSONEncoder().encode(configDto))
        } catch {
            homes = previousHomes
            throw error
        }
        readReport = ConfigReadReport()
    }

    struct LoadedConfig {
        let service: HomeAutomationConfigService
        let automations: [any Automatable]
        let report: ConfigReadReport
    }

    /// - Parameter database: Resolved per query, so saves are not tied to one event loop's pool.
    static func load(from database: @escaping @Sendable () -> any Database) async -> LoadedConfig {
        let persist: @Sendable (Data) async throws -> Void = { try await ConfigItem.save(json: $0, on: database()) }
        do {
            if try await ConfigItem.loadJSON(on: database()) == nil, FileManager.default.fileExists(atPath: legacyFileURL.path) {
                log.notice("Importing legacy config file into the database")
                try await persist(try Data(contentsOf: legacyFileURL))
            }
            return decode(try await ConfigItem.loadJSON(on: database()), persist: persist, logger: log)
        } catch {
            log.critical("Failed to load config - falling back to default config", metadata: ["error": "\(error)"])
            return LoadedConfig(service: Self(readReport: .unreadable, persist: persist), automations: [], report: .unreadable)
        }
    }

    /// Falls back to no homes. An automation that cannot be decoded is skipped (critical log), the others run.
    static func decode(_ json: Data?, persist: @escaping @Sendable (Data) async throws -> Void, logger: Logger) -> LoadedConfig {
        guard let json else {
            return LoadedConfig(service: Self(persist: persist), automations: [], report: ConfigReadReport())
        }
        do {
            let stored = try JSONDecoder().decode(LossyConfig.self, from: json)
            for skipped in stored.report.skippedAutomations {
                let metadata: Logger.Metadata = ["type": "\(skipped.type)", "automation": "\(skipped.name)"]
                logger.critical("Skipping an automation of the stored config that cannot be decoded", metadata: metadata)
            }
            return LoadedConfig(service: Self(homes: stored.config.homes, readReport: stored.report, persist: persist),
                          automations: stored.config.automations.map(\.automation),
                          report: stored.report)
        } catch {
            logger.critical("Failed to decode the stored config - falling back to default config", metadata: ["error": "\(error)"])
            return LoadedConfig(service: Self(readReport: .unreadable, persist: persist), automations: [], report: .unreadable)
        }
    }
}
