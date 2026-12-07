//
//  CommandPort.swift
//  HAApplicationLayer
//

import HAModels

/// Why a command did not run to its end.
public enum CoreCommandError: Error, Equatable {
    /// The state that was just set cannot be read back.
    case stateUnreadable(PropertyKey)
    /// A deploy with queries that fit no function of the directory (ADR-009).
    case unmatchedQueries([FunctionQuery])
    /// A deploy in which several automations share a name; lanes, runs and the journal hang on the name.
    case duplicateNames([String])
    /// The stored config was not read completely, so a change would not be stored; only a deploy replaces it.
    case storedConfigIncomplete
    /// The core did not answer in time; the command is handled when the event loop reaches it.
    case timedOut(command: String)
    /// The command was dropped before the event loop took it (the stream ended, the server is shutting down); it will not run.
    case dropped
}

/// The one way the API layer writes into the server core. The API layer reads through repositories and knows
/// no `HomeManager` or `AutomationService`; an implementation hands each command to the core.
public protocol CommandPort: Sendable {
    /// Sets the state of a server-owned property with origin `app` and answers the new state.
    func setState(_ key: PropertyKey, value: Value) async throws -> StateChange
    /// Activates (`true`) or deactivates (`false`) an automation by name.
    func setAutomationActive(name: String, to isActive: Bool) async throws
    /// Cancels the run of an automation by name; nothing happens when it is not running.
    func stopAutomation(name: String) async throws
    /// Ends the Live Activity of the fireplace reminder on every device; changes no state.
    func endFireplaceReminder() async throws
    /// Replaces the deployed automations and stores them with the locations of the homes.
    /// - Parameter skipValidation: Deploy although a query fits no function of the directory.
    func deploy(_ automations: [any Automatable], homes: [HomeLocation], skipValidation: Bool) async throws
}
