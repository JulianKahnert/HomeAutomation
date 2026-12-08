//
//  Scheduler.swift
//  HomeAutomationServer
//

import Foundation
import Logging
import Shared

/// A job with a cadence. The ``Scheduler`` calls it; it never loops or sleeps itself.
///
/// Public so a ``ServerPlugin`` can add its own.
public protocol ScheduledJob: Sendable {
    /// Identifies the job in logs and in the scheduler's bookkeeping; unique among all jobs.
    var name: String { get }
    /// What the job is called to a human: the status board and the reason `/health` gives when the job is degraded.
    var displayName: String { get }
    /// A whole number of minutes; the job runs on every full minute that is a multiple of it.
    var cadence: Duration { get }
    /// Also run once when the scheduler starts, before the first aligned minute.
    var runsAtStart: Bool { get }
    /// How many failed runs in a row make the job degraded, and with it the server (`/health` answers 503, the
    /// `HealthCheck` automation reports a failure); `nil` (the default): the job is never degraded.
    var degradedAfterFailures: Int? { get }
    /// - Parameter plannedAt: The full minute the run was planned for, not the moment it actually started.
    func run(plannedAt: Date) async throws
}

extension ScheduledJob {
    public var runsAtStart: Bool { false }
    public var degradedAfterFailures: Int? { nil }
}

/// The time source of the ``Scheduler``, replaced in tests.
protocol SchedulerClock: Sendable {
    var now: Date { get }
    func sleep(until date: Date) async throws
}

struct SystemSchedulerClock: SchedulerClock {
    var now: Date { Date() }

    func sleep(until date: Date) async throws {
        try await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
    }
}

/// Calls jobs on the full minute and passes the planned date on. Every run gets its own task, so a slow job
/// delays neither the clock nor another job; a run is skipped while the previous run of the same job is still
/// running. A failing job is logged and does not stop the others. Knows no table.
actor Scheduler: Log {
    private let clock: any SchedulerClock
    private let jobs: [any ScheduledJob]
    private var running: Set<String> = []
    private var successes: [String: Date] = [:]
    private let disturbances = Disturbances<String>()
    private var statuses: [String: JobStatus] = [:]

    init(clock: any SchedulerClock = SystemSchedulerClock(), jobs: [any ScheduledJob]) {
        self.clock = clock
        self.jobs = jobs
        for job in jobs {
            statuses[job.name] = Self.initialStatus(of: job)
        }
    }

    private static func initialStatus(of job: any ScheduledJob) -> JobStatus {
        JobStatus(name: job.name,
                  displayName: job.displayName,
                  cadenceMinutes: cadenceMinutes(of: job),
                  degradedAfterFailures: job.degradedAfterFailures)
    }

    /// The status of every job, in the order of the jobs.
    var jobStatuses: [JobStatus] { jobs.compactMap { statuses[$0.name] } }

    private static func cadenceMinutes(of job: any ScheduledJob) -> Int {
        max(1, Int(job.cadence.timeInterval / 60))
    }

    /// The jobs that failed as often in a row as their threshold says, in the order of the jobs.
    var degradedJobs: [JobStatus] { jobStatuses.filter { $0.state == .degraded } }

    /// Why the server counts as degraded because of its jobs: `<displayName>: <lastError>` per degraded job, joined by
    /// `; `; `nil` when no job is degraded.
    var degradedReason: String? {
        let reasons = degradedJobs.map { "\($0.displayName): \($0.lastError ?? "failed")" }
        return reasons.isEmpty ? nil : reasons.joined(separator: "; ")
    }

    func isRunning(_ name: String) -> Bool { running.contains(name) }

    /// The time of the last successful run per job name; a job that never succeeded is absent.
    var lastSuccesses: [String: Date] { successes }

    func run() async {
        let started = clock.now
        for job in jobs where job.runsAtStart {
            start(job, plannedAt: started)
        }
        var next = Self.nextMinute(after: started)
        while !Task.isCancelled {
            do {
                try await clock.sleep(until: next)
            } catch {
                return
            }
            tick(plannedAt: next)
            next = next.addingTimeInterval(60)
            // After a long stall (paused container, sleeping host, clock jump) the missed minutes would fire
            // back to back with stale planned dates: skip them.
            let now = clock.now
            if now >= next.addingTimeInterval(60) {
                log.warning("Scheduler fell behind, skipping the missed minutes", metadata: ["behindSeconds": "\(Int(now.timeIntervalSince(next)))"])
                next = Self.nextMinute(after: now)
            }
        }
    }

    /// Starts every job that is due at `planned`; returns without waiting for them.
    func tick(plannedAt planned: Date) {
        let minute = Int((planned.timeIntervalSince1970 / 60).rounded(.down))
        for job in jobs {
            let every = Self.cadenceMinutes(of: job)
            guard minute % every == 0 else { continue }
            start(job, plannedAt: planned)
        }
    }

    private func start(_ job: any ScheduledJob, plannedAt planned: Date) {
        guard running.insert(job.name).inserted else {
            log.warning("Skipping a job: the previous run is still running", metadata: ["job": "\(job.name)"])
            return
        }
        Task {
            await execute(job, plannedAt: planned)
        }
    }

    private func execute(_ job: any ScheduledJob, plannedAt planned: Date) async {
        do {
            try await job.run(plannedAt: planned)
            let now = clock.now
            successes[job.name] = now
            var status = statuses[job.name] ?? Self.initialStatus(of: job)
            status.lastRunAt = now
            status.lastSuccessAt = now
            status.consecutiveFailures = 0
            status.state = .ok
            statuses[job.name] = status
            if await disturbances.recovered(job.name) {
                log.info("Job works again", metadata: ["job": "\(job.name)"])
            }
        } catch {
            var status = statuses[job.name] ?? Self.initialStatus(of: job)
            status.lastRunAt = clock.now
            status.consecutiveFailures += 1
            status.lastError = "\(error)"
            if let threshold = job.degradedAfterFailures, status.consecutiveFailures >= threshold {
                status.state = .degraded
            } else {
                status.state = .failing
            }
            statuses[job.name] = status
            // Once per disturbance: a source that stays down is not logged on every run.
            if await disturbances.began(job.name) {
                log.error("Job failed", metadata: ["job": "\(job.name)", "error": "\(error)"])
            } else {
                log.debug("Job still failing", metadata: ["job": "\(job.name)", "error": "\(error)"])
            }
        }
        running.remove(job.name)
    }

    static func nextMinute(after date: Date) -> Date {
        Date(timeIntervalSince1970: ((date.timeIntervalSince1970 / 60).rounded(.down) + 1) * 60)
    }
}
