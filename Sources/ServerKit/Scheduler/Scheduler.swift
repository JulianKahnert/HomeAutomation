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
    /// A whole number of minutes; the job runs on every full minute that is a multiple of it.
    var cadence: Duration { get }
    /// Also run once when the scheduler starts, before the first aligned minute.
    var runsAtStart: Bool { get }
    /// - Parameter plannedAt: The full minute the run was planned for, not the moment it actually started.
    /// How many failed runs in a row make the scheduler send one push; `nil` (the default) sends none. The push is
    /// sent once when the failures reach exactly this number, and once more when the job first works again.
    var failureAlertThreshold: Int? { get }
    func run(plannedAt: Date) async throws
}

extension ScheduledJob {
    public var runsAtStart: Bool { false }
    public var failureAlertThreshold: Int? { nil }
}

/// What the scheduler knows about one job, in memory only: it starts empty with the server. Returned by `GET /jobs/status`.
public struct JobStatus: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable {
        /// The last run succeeded.
        case ok
        /// The last run failed.
        case failing
        /// No run has finished yet.
        case neverRun
    }

    public let name: String
    /// The job's cadence in whole minutes.
    public let cadenceMinutes: Int
    /// When the last run finished, successful or not.
    public var lastRunAt: Date?
    public var lastSuccessAt: Date?
    public var consecutiveFailures: Int
    /// The error of the last failed run; kept after a success until the next failure replaces it.
    public var lastError: String?
    public var state: State

    init(name: String, cadenceMinutes: Int) {
        self.name = name
        self.cadenceMinutes = cadenceMinutes
        self.lastRunAt = nil
        self.lastSuccessAt = nil
        self.consecutiveFailures = 0
        self.lastError = nil
        self.state = .neverRun
    }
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
    /// Jobs for which the failure push went out and the recovery push is still due.
    private var alerted: Set<String> = []
    /// Sends a push: title, message, id (collapse id).
    private let notify: @Sendable (_ title: String, _ message: String, _ id: String) async -> Void

    init(clock: any SchedulerClock = SystemSchedulerClock(),
         jobs: [any ScheduledJob],
         notify: @escaping @Sendable (_ title: String, _ message: String, _ id: String) async -> Void = { _, _, _ in }) {
        self.clock = clock
        self.jobs = jobs
        self.notify = notify
        for job in jobs {
            statuses[job.name] = JobStatus(name: job.name, cadenceMinutes: Self.cadenceMinutes(of: job))
        }
    }

    /// The status of every job, in the order of the jobs.
    var jobStatuses: [JobStatus] { jobs.compactMap { statuses[$0.name] } }

    private static func cadenceMinutes(of job: any ScheduledJob) -> Int {
        max(1, Int(job.cadence.timeInterval / 60))
    }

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
            var status = statuses[job.name] ?? JobStatus(name: job.name, cadenceMinutes: Self.cadenceMinutes(of: job))
            status.lastRunAt = now
            status.lastSuccessAt = now
            status.consecutiveFailures = 0
            status.state = .ok
            statuses[job.name] = status
            if await disturbances.recovered(job.name) {
                log.info("Job works again", metadata: ["job": "\(job.name)"])
            }
            if alerted.remove(job.name) != nil {
                await notify("\(job.name) läuft wieder", "Der Job \(job.name) war gestört und liefert wieder Werte.", "job-status|\(job.name)")
            }
        } catch {
            var status = statuses[job.name] ?? JobStatus(name: job.name, cadenceMinutes: Self.cadenceMinutes(of: job))
            status.lastRunAt = clock.now
            status.consecutiveFailures += 1
            status.lastError = "\(error)"
            status.state = .failing
            statuses[job.name] = status
            if let threshold = job.failureAlertThreshold, status.consecutiveFailures == threshold {
                alerted.insert(job.name)
                await notify("\(job.name) gestört",
                             "Der Job \(job.name) ist \(threshold)-mal in Folge fehlgeschlagen: \(status.lastError ?? "")",
                             "job-status|\(job.name)")
            }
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
