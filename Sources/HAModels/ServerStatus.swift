//
//  ServerStatus.swift
//  HAModels
//

import Foundation

/// What the scheduler knows about one job, in memory only: it starts empty with the server. Part of `GET /status`.
public struct JobStatus: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable {
        /// Green: the last run succeeded.
        case healthy = "ok"
        /// Yellow: the last run failed, once or more in a row; the job has not (yet) called it a problem. Nothing else happens.
        case failing
        /// Red: the job reported a problem for a human (`JobOutcome.degraded`); the healthcheck ping fails, `/health` stays 200.
        case degraded
        /// Red: like `degraded`, and `/health` answers 503 (`JobOutcome.serverDegraded`). The Controller treats it like `degraded`.
        case serverDegraded
        /// No run has finished yet.
        case neverRun
    }

    public let name: String
    /// What the job is called to a human (the status board, the health reason).
    public let displayName: String
    /// The job's cadence in whole minutes.
    public let cadenceMinutes: Int
    /// When the last run finished, successful or not.
    public var lastRunAt: Date?
    public var lastSuccessAt: Date?
    public var consecutiveFailures: Int
    /// The reason of the last run that was not ok; kept after a success until the next failure replaces it.
    public var lastError: String?
    public var state: State

    public init(name: String,
                displayName: String,
                cadenceMinutes: Int,
                lastRunAt: Date? = nil,
                lastSuccessAt: Date? = nil,
                consecutiveFailures: Int = 0,
                lastError: String? = nil,
                state: State = .neverRun) {
        self.name = name
        self.displayName = displayName
        self.cadenceMinutes = cadenceMinutes
        self.lastRunAt = lastRunAt
        self.lastSuccessAt = lastSuccessAt
        self.consecutiveFailures = consecutiveFailures
        self.lastError = lastError
        self.state = state
    }
}

/// The answer of `GET /status`: the adapter link and every scheduled job.
public struct ServerStatus: Codable, Sendable, Equatable {
    public struct Adapter: Codable, Sendable, Equatable {
        /// The raw value of the link state: `connected`, `connecting` (not up yet) or another value a newer server sends.
        public let state: String

        public init(state: String) {
            self.state = state
        }

        public var isConnected: Bool { state == "connected" }
    }

    public let adapter: Adapter
    public let jobs: [JobStatus]

    public init(adapter: Adapter, jobs: [JobStatus]) {
        self.adapter = adapter
        self.jobs = jobs
    }
}
