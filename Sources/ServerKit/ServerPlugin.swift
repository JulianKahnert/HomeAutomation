import Foundation
// A plugin's API is made of these modules' types (`HomeManagable`, `PropertyKey`, `Value`, `Origin`, `Logger`), so ServerKit
// passes them on: a plugin imports `ServerKit` and needs no product of its own for them.
@_exported import HAModels
@_exported import Logging
import Vapor

/// An extension of the server that lives in another package: it links `ServerKit`, passes its plugins to
/// ``runServer(plugins:)`` and so adds behavior without a change to this repository.
///
/// Every requirement has a default implementation that adds nothing, so a plugin implements only what it extends and a
/// hook added later does not break it.
public protocol ServerPlugin: Sendable {
    /// Jobs the scheduler runs next to the built-in ones. Called once, while the server starts, after the home manager
    /// exists. A job reports values with ``HomeManagable/report(_:value:origin:)``, `origin` `.job(name)`.
    func scheduledJobs(_ context: ServerPluginContext) async -> [any ScheduledJob]
}

extension ServerPlugin {
    public func scheduledJobs(_ context: ServerPluginContext) async -> [any ScheduledJob] { [] }
}

/// What a ``ServerPlugin`` may use of the running server: the home manager, a logger and the environment. Nothing of
/// Vapor, so the server's internals stay free to change.
public struct ServerPluginContext: Sendable {
    /// Reads states and reports values (`report`, `key(home:room:type:)`).
    public let homeManager: any HomeManagable
    public let logger: Logger
    /// The value of an environment variable (Docker Compose, `.env`); `nil` when it is not set.
    public let environment: @Sendable (String) -> String?
    /// Where the job states are kept; a job reaches its own through ``jobState(for:)``.
    public let jobStateStorage: any JobStateStorage

    public init(homeManager: any HomeManagable,
                logger: Logger,
                environment: @escaping @Sendable (String) -> String? = { Environment.get($0) },
                jobStateStorage: any JobStateStorage = InMemoryJobStateStorage()) {
        self.homeManager = homeManager
        self.logger = logger
        self.environment = environment
        self.jobStateStorage = jobStateStorage
    }

    /// The state of the job `jobName`: one `Codable` value that survives a server restart. A job sees only its own.
    public func jobState(for jobName: String) -> JobState {
        JobState(jobName: jobName, storage: jobStateStorage)
    }

    /// The jobs of all `plugins`, in the order of the plugins.
    static func scheduledJobs(of plugins: [any ServerPlugin], context: ServerPluginContext) async -> [any ScheduledJob] {
        var jobs: [any ScheduledJob] = []
        for plugin in plugins {
            jobs += await plugin.scheduledJobs(context)
        }
        return jobs
    }
}
