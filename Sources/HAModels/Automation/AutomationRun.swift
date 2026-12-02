//
//  AutomationRun.swift
//  HAModels
//

import Foundation

/// One execution of an automation: what triggered it, when it ran and how it ended.
public struct AutomationRun: Identifiable, Codable, Sendable, Equatable {
    public enum Outcome: String, Codable, Sendable, CaseIterable {
        case running
        case completed
        /// A newer trigger of the same automation replaced this run.
        case superseded
        /// Stopped via the API.
        case stopped
        case failed
        /// The server restarted while the run was in progress.
        case interrupted
    }

    public let id: UUID
    public let automationName: String
    public let startedAt: Date
    public var endedAt: Date?
    public let trigger: AutomationTrigger
    public var outcome: Outcome
    public var errorDescription: String?

    public init(id: UUID = UUID(), automationName: String, startedAt: Date, endedAt: Date? = nil, trigger: AutomationTrigger, outcome: Outcome, errorDescription: String? = nil) {
        self.id = id
        self.automationName = automationName
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.trigger = trigger
        self.outcome = outcome
        self.errorDescription = errorDescription
    }
}

/// The `HomeEvent` that started an `AutomationRun`, reduced to what a person needs to read.
public struct AutomationTrigger: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case entityChange
        case time
        case sunrise
        case sunset
        case serverStart
        case configDeploy
        /// Only in stored runs from before the fireplace became an entity.
        case fireplace
    }

    public let kind: Kind
    public let key: PropertyKey?
    public let summary: String

    public init(kind: Kind, key: PropertyKey?, summary: String) {
        self.kind = kind
        self.key = key
        self.summary = summary
    }

    public func appending(_ detail: String) -> Self {
        Self(kind: kind, key: key, summary: "\(summary) · \(detail)")
    }
}

extension HomeEvent {
    public var trigger: AutomationTrigger {
        switch self {
        case .change(let reading):
            let place = reading.place
            let summary = "\(EntityHistoryItem(reading.item).valueDescription) · \(place.device?.name ?? place.function?.name ?? reading.key.type.rawValue) (\(place.room?.name ?? place.home.name))"
            return AutomationTrigger(kind: .entityChange, key: reading.key, summary: summary)
        case .time(let date):
            return AutomationTrigger(kind: .time, key: nil, summary: "Schedule \(date.formatted(date: .omitted, time: .shortened))")
        case .sunrise(let home):
            return AutomationTrigger(kind: .sunrise, key: nil, summary: "Sunrise (\(home.name))")
        case .sunset(let home):
            return AutomationTrigger(kind: .sunset, key: nil, summary: "Sunset (\(home.name))")
        case .serverStarted:
            return AutomationTrigger(kind: .serverStart, key: nil, summary: "Server started")
        case .configDeployed:
            return AutomationTrigger(kind: .configDeploy, key: nil, summary: "Configuration deployed")
        }
    }
}

/// Persistence of `AutomationRun`s; implemented by the server's database.
public protocol AutomationRunRepository: Sendable {
    func add(_ run: AutomationRun) async throws
    func finish(_ id: UUID, outcome: AutomationRun.Outcome, endedAt: Date, errorDescription: String?) async throws
    /// Newest first.
    func runs(for automationName: String, startDate: Date?, endDate: Date?, limit: Int) async throws -> [AutomationRun]
    /// Newest first, across all automations.
    func latestRuns(since date: Date, limit: Int) async throws -> [AutomationRun]
    /// Keyed by automation name.
    func latestRunPerAutomation() async throws -> [String: AutomationRun]
    func markRunningAsInterrupted() async throws
}
