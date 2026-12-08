//
//  ServerStatus.swift
//  HAModels
//

import Foundation

/// What the scheduler knows about one job, in memory only: it starts empty with the server. Part of `GET /status`.
public struct JobStatus: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable {
        /// Green: the last run succeeded.
        case ok
        /// Yellow: the last run failed, once or more in a row, but not often enough to degrade the job (or the job has no threshold).
        case failing
        /// Red: as many failed runs in a row as the job's ``degradedAfterFailures`` names. Degrades the server.
        case degraded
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
    /// The error of the last failed run; kept after a success until the next failure replaces it.
    public var lastError: String?
    public var state: State
    /// How many failed runs in a row degrade the job; `nil`: the job is never degraded.
    public let degradedAfterFailures: Int?

    public init(name: String,
                displayName: String,
                cadenceMinutes: Int,
                degradedAfterFailures: Int? = nil,
                lastRunAt: Date? = nil,
                lastSuccessAt: Date? = nil,
                consecutiveFailures: Int = 0,
                lastError: String? = nil,
                state: State = .neverRun) {
        self.name = name
        self.displayName = displayName
        self.cadenceMinutes = cadenceMinutes
        self.degradedAfterFailures = degradedAfterFailures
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
