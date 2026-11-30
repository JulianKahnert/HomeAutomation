//
//  AutomationRepository.swift
//  HomeAutomationKit
//

import HAModels

/// Stores the deployed automations, including their active state.
public protocol AutomationRepository: Sendable {
    /// - Parameter homes: The locations of the homes a deployed config names, stored along with the automations; `nil` keeps
    ///   the stored ones.
    func save(_ automations: [any Automatable], homes: [HomeLocation]?) async throws
    /// Throws when a save without homes would be refused, so a change is refused before it is applied in memory.
    func ensureSavable() async throws
}

public extension AutomationRepository {
    func ensureSavable() async throws {}
}

/// Keeps the last saved automations in memory; for tests and previews.
public actor InMemoryAutomationRepository: AutomationRepository {
    public private(set) var saved: [any Automatable] = []

    public init() {}

    public func save(_ automations: [any Automatable], homes: [HomeLocation]?) async throws {
        saved = automations
    }
}
