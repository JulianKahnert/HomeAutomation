//
//  WriteCommand.swift
//  HomeAutomationServer
//

import HAApplicationLayer
import HAModels
import Logging
import Shared
import Synchronization

/// What the event loop takes from its stream: an event of the house, or a write of the API. Both take the same
/// way, in the order they arrive, so a write is ordered after every event that was queued before it.
enum HomeInput: Sendable {
    case event(HomeEvent)
    case write(WriteCommand)
}

/// A write of the API layer on its way into the event loop, with the handle the loop answers on.
struct WriteCommand: Sendable {
    enum Kind: Sendable {
        case setState(PropertyKey, Value)
        case setAutomationActive(name: String, isActive: Bool)
        case stopAutomation(name: String)
        case endFireplaceReminder
        case deploy([any Automatable], homes: [HomeLocation])

        /// For the log line of a command that timed out.
        var name: String {
            switch self {
            case .setState(let key, _): return "setState(\(key))"
            case .setAutomationActive(let name, let isActive): return "\(isActive ? "activate" : "deactivate")(\(name))"
            case .stopAutomation(let name): return "stop(\(name))"
            case .endFireplaceReminder: return "endFireplaceReminder"
            case .deploy: return "deploy"
            }
        }
    }

    let kind: Kind
    private let completion: WriteCompletion

    /// - Parameter complete: Resolves the caller's wait: the new state for `setState`, `nil` for every other kind.
    ///   Called once: by the loop, or with ``CoreCommandError/dropped`` when the command is released unhandled.
    init(kind: Kind, complete: @escaping @Sendable (Result<StateChange?, any Error>) -> Void) {
        self.kind = kind
        self.completion = WriteCompletion(complete)
    }

    func complete(_ result: Result<StateChange?, any Error>) {
        completion.resolve(result)
    }
}

/// Resolves a caller's wait exactly once. When the last copy of the command is released without an answer (the stream
/// ended with the write still in it), the caller gets ``CoreCommandError/dropped`` instead of waiting forever with a
/// leaked continuation.
private final class WriteCompletion: Sendable {
    private let handler: Mutex<(@Sendable (Result<StateChange?, any Error>) -> Void)?>

    init(_ handler: @escaping @Sendable (Result<StateChange?, any Error>) -> Void) {
        self.handler = Mutex(handler)
    }

    func resolve(_ result: Result<StateChange?, any Error>) {
        handler.withLock { $0.take() }?(result)
    }

    deinit {
        handler.withLock { $0.take() }?(.failure(CoreCommandError.dropped))
    }
}

/// The command port over the event flow: every command enters the core as an event in the stream the adapter and the
/// jobs feed, and the caller waits for the loop to answer.
struct EventFlowCommandPort: CommandPort, Log {
    /// How long a caller waits for the loop; the command is handled later all the same.
    static let defaultTimeout: Duration = .seconds(5)

    let sink: HomeEventSink
    var timeout: Duration = Self.defaultTimeout
    /// Of the queries a deploy names: those that fit no function of the directory. Asked before the command enters the
    /// loop, so a slow answer never holds the loop.
    let unmatchedQueries: @Sendable ([FunctionQuery]) async throws -> [FunctionQuery]

    func setState(_ key: PropertyKey, value: Value) async throws -> StateChange {
        guard let change = try await send(.setState(key, value)) else { throw CoreCommandError.stateUnreadable(key) }
        return change
    }

    func setAutomationActive(name: String, to isActive: Bool) async throws {
        _ = try await send(.setAutomationActive(name: name, isActive: isActive))
    }

    func stopAutomation(name: String) async throws {
        _ = try await send(.stopAutomation(name: name))
    }

    func endFireplaceReminder() async throws {
        _ = try await send(.endFireplaceReminder)
    }

    func deploy(_ automations: [any Automatable], homes: [HomeLocation], skipValidation: Bool) async throws {
        if skipValidation {
            // Deliberate escape hatch for deploying a config before all devices exist in HomeKit (or while the inventory
            // is not there yet). It must never be silent: an automation whose query fits nothing does nothing.
            let count = Set(automations.flatMap { $0.getQueries() }).count
            log.warning("Accepting config with skipValidation=true, queries were not checked against the directory", metadata: ["queries": "\(count)"])
        } else {
            var seen = Set<FunctionQuery>()
            let queries = automations.flatMap { $0.getQueries() }.filter { seen.insert($0).inserted }
            let missing = try await unmatchedQueries(queries)
            guard missing.isEmpty else { throw CoreCommandError.unmatchedQueries(missing) }
        }
        _ = try await send(.deploy(automations, homes: homes))
    }

    private func send(_ kind: WriteCommand.Kind) async throws -> StateChange? {
        // A request that is already cancelled enqueues nothing.
        try Task.checkCancellation()
        let command = kind.name
        let sink = sink
        let timedOut: @Sendable () -> any Error = {
            Self.log.warning("The event loop did not answer in time, the command is handled when it gets there", metadata: ["command": "\(command)"])
            return CoreCommandError.timedOut(command: command)
        }
        let enter: @Sendable () async throws -> StateChange? = {
            try await withCheckedThrowingContinuation { continuation in
                sink.yield(.write(WriteCommand(kind: kind, complete: { continuation.resume(with: $0) })))
            }
        }
        return try await raceTimeout(timeout, timeoutError: timedOut, operation: enter)
    }
}
