//
//  JobState.swift
//  HomeAutomationServer
//

import Foundation

/// Where the job states live: one JSON document per job name. ``DbJobStateStorage`` is the database, ``InMemoryJobStateStorage``
/// keeps them in memory (tests, and a server without a database).
public protocol JobStateStorage: Sendable {
    /// The stored JSON of a job; `nil` when it has none.
    func load(jobName: String) async throws -> Data?
    /// Replaces the stored JSON of a job.
    func save(_ json: Data, jobName: String) async throws
}

/// The state of one scheduled job: one `Codable` value under the job's name, which survives a server restart. A job that
/// has to remember something between runs (what it saw last) keeps it here instead of in a property of its own.
public struct JobState: Sendable {
    public let jobName: String
    private let storage: any JobStateStorage

    public init(jobName: String, storage: any JobStateStorage) {
        self.jobName = jobName
        self.storage = storage
    }

    /// The saved value; `nil` when there is none, it cannot be read or it no longer decodes (an older shape): all three
    /// mean "no state", and the next ``save(_:)`` replaces it.
    public func load<Value: Decodable>(_ type: Value.Type = Value.self) async -> Value? {
        guard let data = try? await storage.load(jobName: jobName) else { return nil }
        return try? JSONDecoder.jobState.decode(Value.self, from: data)
    }

    /// Replaces the saved value.
    public func save<Value: Encodable>(_ value: Value) async throws {
        try await storage.save(try JSONEncoder.jobState.encode(value), jobName: jobName)
    }
}

extension JSONEncoder {
    fileprivate static var jobState: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

extension JSONDecoder {
    fileprivate static var jobState: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// Job states in memory.
public final class InMemoryJobStateStorage: JobStateStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var documents: [String: Data] = [:]

    public init() {}

    public func load(jobName: String) async throws -> Data? {
        lock.withLock { documents[jobName] }
    }

    public func save(_ json: Data, jobName: String) async throws {
        lock.withLock { documents[jobName] = json }
    }
}
