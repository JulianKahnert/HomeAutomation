import Foundation

/// Runs `jobs` concurrently and calls `handle` with each result as soon as its job finished, so one slow job
/// does not hold back the others. A job returning `nil` is dropped.
public func passOnAsCompleted<T: Sendable>(
    _ jobs: [@Sendable () async -> T?],
    priority: TaskPriority,
    handle: (T) async -> Void
) async {
    await withTaskGroup(of: T?.self) { group in
        for job in jobs {
            group.addTask(priority: priority) { await job() }
        }
        for await result in group {
            if let result { await handle(result) }
        }
    }
}
