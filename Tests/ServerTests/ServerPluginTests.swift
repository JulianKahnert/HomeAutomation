import Foundation
import HAApplicationLayer
import HAModels
import Logging
@testable import ServerKit
import Testing

private struct PluginJob: ScheduledJob {
    let name = "plugin-job"
    let displayName = "Plugin"
    let cadence: Duration = .minutes(1)
    let runsAtStart = true
    let onRun: @Sendable (Date) -> Void
    func run(_ context: JobRunContext) async throws -> JobOutcome {
        onRun(context.plannedAt)
        return .ok
    }
}

private struct JobPlugin: ServerPlugin {
    let onRun: @Sendable (Date) -> Void
    func scheduledJobs(_ context: ServerPluginContext) async -> [any ScheduledJob] {
        [PluginJob(onRun: onRun), PluginJob(onRun: onRun)]
    }
}

/// Adds nothing: relies on the default implementation.
private struct EmptyPlugin: ServerPlugin {}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

struct ServerPluginTests {
    private func makeContext() async -> ServerPluginContext {
        let homeManager = await HomeManager(getAdapter: { nil },
                                            storageRepo: MemoryStorage(),
                                            notificationSender: SilentSender(),
                                            location: Location(latitude: 52.52, longitude: 13.405))
        return ServerPluginContext(homeManager: homeManager,
                                   logger: Logger(label: "test"),
                                   environment: { $0 == "PLUGIN_TEST" ? "yes" : nil })
    }

    @Test func theContextHandsOutTheJobStateScopedToAName() async throws {
        let storage = InMemoryJobStateStorage()
        let context = ServerPluginContext(homeManager: await makeContext().homeManager,
                                          logger: Logger(label: "test"),
                                          jobStateStorage: storage)
        try await context.jobState(for: "gas").save(["pulses": 7])
        #expect(await JobState(jobName: "gas", storage: storage).load([String: Int].self) == ["pulses": 7])
        #expect(await context.jobState(for: "water").load([String: Int].self) == nil)
    }

    @Test func collectsTheJobsOfAllPluginsInOrder() async {
        let context = await makeContext()
        let jobs = await ServerPluginContext.scheduledJobs(of: [EmptyPlugin(), JobPlugin { _ in }, EmptyPlugin()], context: context)
        #expect(jobs.map(\.name) == ["plugin-job", "plugin-job"])
    }

    @Test func noPluginsAddNoJobs() async {
        let jobs = await ServerPluginContext.scheduledJobs(of: [], context: await makeContext())
        #expect(jobs.isEmpty)
    }

    @Test func theContextPassesTheEnvironmentOn() async {
        let context = await makeContext()
        #expect(context.environment("PLUGIN_TEST") == "yes")
        #expect(context.environment("OTHER") == nil)
    }

    @Test func aPluginJobRunsAtStartInTheScheduler() async {
        let counter = Counter()
        let jobs = await ServerPluginContext.scheduledJobs(of: [JobPlugin { _ in counter.increment() }], context: await makeContext())
        let scheduler = Scheduler(jobs: jobs)
        let task = Task { await scheduler.run() }
        for _ in 0..<500 where counter.value == 0 {
            try? await Task.sleep(for: .milliseconds(5))
        }
        task.cancel()
        // Both jobs share a name, so the scheduler skips the second while the first runs or runs it after; at least one ran.
        #expect(counter.value >= 1)
    }
}
