//
//  ConfigReadReport.swift
//  HomeAutomationServer
//

import Foundation
import HAImplementations
import HAModels

/// An automation of the stored config that could not be decoded.
struct SkippedAutomation: Sendable, Equatable {
    let type: String
    let name: String
}

/// What reading the stored config found. Anything but a complete read keeps the server from writing the config back.
struct ConfigReadReport: Sendable, Equatable {
    var isReadable = true
    var skippedAutomations: [SkippedAutomation] = []
    var duplicateNames: [String] = []

    var isComplete: Bool { isReadable && skippedAutomations.isEmpty && duplicateNames.isEmpty }

    static let unreadable = ConfigReadReport(isReadable: false)
}

/// The stored config, decoded automation by automation, so one that cannot be read does not take the others along.
struct LossyConfig: Decodable {
    let config: ConfigDTO
    let report: ConfigReadReport

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    /// One element of `automations`: the automation, or its type and name for the log when it cannot be decoded.
    private struct Entry: Decodable {
        let automation: AnyAutomation?
        let skipped: SkippedAutomation?

        init(from decoder: any Decoder) throws {
            do {
                automation = try AnyAutomation(from: decoder)
                skipped = nil
            } catch {
                automation = nil
                let container = try? decoder.container(keyedBy: Key.self)
                let type = container?.allKeys.first
                // An enum case with a payload encodes as `{"case": {"_0": {...}}}`.
                let payload = type.flatMap { try? container?.nestedContainer(keyedBy: Key.self, forKey: $0) }
                let fields = try? payload?.nestedContainer(keyedBy: Key.self, forKey: Key(stringValue: "_0"))
                let name = try? fields?.decode(String.self, forKey: Key(stringValue: "name"))
                skipped = SkippedAutomation(type: type?.stringValue ?? "unknown", name: name ?? "unknown")
            }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case location, automations
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let location = try container.decode(Location.self, forKey: .location)
        let entries = try container.decode([Entry].self, forKey: .automations)
        let automations = entries.compactMap(\.automation)
        var report = ConfigReadReport()
        report.skippedAutomations = entries.compactMap(\.skipped)
        report.duplicateNames = Dictionary(grouping: automations.map(\.automation.name), by: { $0 }).filter { $0.value.count > 1 }.keys.sorted()
        config = ConfigDTO(location: location, automations: automations)
        self.report = report
    }
}
