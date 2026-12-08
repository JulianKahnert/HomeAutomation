//
//  SyncGate.swift
//  HomeAutomationServer
//

/// Lets one directory sync run at a time. An actor alone is not enough: it lets a second caller in whenever the
/// first one awaits, and a sync reads a snapshot and writes the changes later, so two parallel syncs would both
/// open a placement for the same move.
actor SyncGate {
    static let shared = SyncGate()

    private var running = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func run<T: Sendable>(_ work: @Sendable () async throws -> T) async rethrows -> T {
        if running {
            await withCheckedContinuation { waiting.append($0) }
        }
        running = true
        defer { release() }
        return try await work()
    }

    private func release() {
        if waiting.isEmpty {
            running = false
        } else {
            waiting.removeFirst().resume()
        }
    }
}
