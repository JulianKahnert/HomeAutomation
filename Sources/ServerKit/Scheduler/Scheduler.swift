//
//  Scheduler.swift
//  HomeAutomationServer
//

import Foundation
import Logging
import Shared

/// What the scheduler tells a job about its past when it calls it.
public struct JobRunContext: Sendable, Equatable {
    /// The full minute the run was planned for, not the moment it actually started.
    public let plannedAt: Date
    /// When the job last returned ``JobOutcome/ok``; `nil` since the server start until the first.
    public let lastSuccessAt: Date?
    /// How many runs in a row did not end ``JobOutcome/ok`` (failed, degraded, or threw); 0 after a success.
    public let consecutiveFailures: Int
    /// When the scheduler was created, i.e. the server started: a job without a success since then can still say
    /// "no success since X".
    public let startedAt: Date

    public init(plannedAt: Date, lastSuccessAt: Date? = nil, consecutiveFailures: Int = 0, startedAt: Date) {
        self.plannedAt = plannedAt
        self.lastSuccessAt = lastSuccessAt
        self.consecutiveFailures = consecutiveFailures
        self.startedAt = startedAt
    }
}

/// What one run of a ``ScheduledJob`` means. The job decides; the ``Scheduler`` only records and acts on it.
public enum JobOutcome: Sendable, Equatable {
    /// The run did its work (or found nothing to do); the job is green.
    case succeeded
    /// The run did not get what it wanted. Logged once per disturbance, the job shows yellow on `/status`; nothing else.
    case failed(reason: String)
    /// A problem that needs a human: the job shows red on `/status` and the `HealthCheck` automation pings
    /// healthchecks.io `/fail` with the reason. `/health` stays 200.
    case degraded(reason: String)
    /// Like ``degraded(reason:)``, and `GET /health` answers 503 too (the Docker container turns unhealthy). Only for a
    /// job whose failure means the server itself does not work.
    case serverDegraded(reason: String)
}

/// A job with a cadence. The ``Scheduler`` calls it; it never loops or sleeps itself.
///
/// Public so a ``ServerPlugin`` can add its own.
public protocol ScheduledJob: Sendable {
    /// Identifies the job in logs and in the scheduler's bookkeeping; unique among all jobs.
    var name: String { get }
    /// What the job is called to a human: the status board and the reason of the alert when the job is degraded.
    var displayName: String { get }
    /// A whole number of minutes; the job runs on every full minute that is a multiple of it.
    var cadence: Duration { get }
    /// Also run once when the scheduler starts, before the first aligned minute.
    var runsAtStart: Bool { get }
    /// Runs the job once and says what the run meant. A thrown error counts as ``JobOutcome/failed(reason:)`` with the
    /// error as reason: the job escalates itself (``JobOutcome/degraded(reason:)``) when `context` says it has been
    /// failing for too long.
    func run(_ context: JobRunContext) async throws -> JobOutcome
}

extension ScheduledJob {
    public var runsAtStart: Bool { false }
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
/// running. A failing job is logged and does not stop the others; what a run means is the job's ``JobOutcome``. Knows no table.
actor Scheduler: Log {
    private let clock: any SchedulerClock
    private let jobs: [any ScheduledJob]
    private var running: Set<String> = []
    private var successes: [String: Date] = [:]
    private let startedAt: Date
    private let disturbances = Disturbances<String>()
    private var statuses: [String: JobStatus] = [:]

    init(clock: any SchedulerClock = SystemSchedulerClock(), jobs: [any ScheduledJob]) {
        self.clock = clock
        self.jobs = jobs
        startedAt = clock.now
        for job in jobs {
            statuses[job.name] = Self.initialStatus(of: job)
        }
    }

    private static func initialStatus(of job: any ScheduledJob) -> JobStatus {
        JobStatus(name: job.name,
                  displayName: job.displayName,
                  cadenceMinutes: cadenceMinutes(of: job))
    }

    /// The status of every job, in the order of the jobs.
    var jobStatuses: [JobStatus] { jobs.compactMap { statuses[$0.name] } }

    private static func cadenceMinutes(of job: any ScheduledJob) -> Int {
        max(1, Int(job.cadence.timeInterval / 60))
    }

    /// The jobs that report a problem for a human: ``JobOutcome/degraded(reason:)`` or ``JobOutcome/serverDegraded(reason:)``.
    var degradedJobs: [JobStatus] { jobStatuses.filter { $0.state == .degraded || $0.state == .serverDegraded } }

    /// Why the healthcheck ping fails because of jobs: `<displayName>: <lastError>` per degraded or server-degraded job,
    /// joined by `; `; `nil` when none is.
    var alertReason: String? { Self.reason(of: degradedJobs) }

    /// Why `/health` answers 503 because of jobs: the same for the server-degraded jobs only; `nil` when none is.
    var serverDegradedReason: String? { Self.reason(of: jobStatuses.filter { $0.state == .serverDegraded }) }

    private static func reason(of jobs: [JobStatus]) -> String? {
        let reasons = jobs.map { "\($0.displayName): \($0.lastError ?? "failed")" }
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
        let previous = statuses[job.name] ?? Self.initialStatus(of: job)
        let context = JobRunContext(plannedAt: planned,
                                    lastSuccessAt: previous.lastSuccessAt,
                                    consecutiveFailures: previous.consecutiveFailures,
                                    startedAt: startedAt)
        let outcome: JobOutcome
        do {
            outcome = try await job.run(context)
        } catch {
            outcome = .failed(reason: "\(error)")
        }
        record(outcome, of: job)
        switch outcome {
        case .succeeded:
            if await disturbances.recovered(job.name) {
                log.info("Job works again", metadata: ["job": "\(job.name)"])
            }
        case .failed(let reason), .degraded(let reason), .serverDegraded(let reason):
            // Once per disturbance: a source that stays down is not logged on every run.
            if await disturbances.began(job.name) {
                log.error("Job failed", metadata: ["job": "\(job.name)", "reason": "\(reason)", "outcome": "\(outcome)"])
            } else {
                log.debug("Job still failing", metadata: ["job": "\(job.name)", "reason": "\(reason)"])
            }
        }
        running.remove(job.name)
    }

    private func record(_ outcome: JobOutcome, of job: any ScheduledJob) {
        let now = clock.now
        var status = statuses[job.name] ?? Self.initialStatus(of: job)
        status.lastRunAt = now
        switch outcome {
        case .succeeded:
            successes[job.name] = now
            status.lastSuccessAt = now
            status.consecutiveFailures = 0
            status.state = .healthy
        case .failed(let reason):
            status.consecutiveFailures += 1
            status.lastError = reason
            status.state = .failing
        case .degraded(let reason):
            status.consecutiveFailures += 1
            status.lastError = reason
            status.state = .degraded
        case .serverDegraded(let reason):
            status.consecutiveFailures += 1
            status.lastError = reason
            status.state = .serverDegraded
        }
        statuses[job.name] = status
    }

    static func nextMinute(after date: Date) -> Date {
        Date(timeIntervalSince1970: ((date.timeIntervalSince1970 / 60).rounded(.down) + 1) * 60)
    }
}
