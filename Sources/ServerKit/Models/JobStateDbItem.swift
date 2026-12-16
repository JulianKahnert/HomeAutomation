//
//  JobStateDbItem.swift
//  HomeAutomationServer
//

import Fluent
import Foundation
import SQLKit
import Vapor

/// The table `jobStates`: one JSON document per job name, with the time it was last written.
enum JobStateDbItem {
    static let schema = "jobStates"
    /// The longest job name the key takes.
    static let nameWidth = 64
}

/// ``JobStateStorage`` in the database (`jobStates`), covered by the `mysqldump` backup.
struct DbJobStateStorage: JobStateStorage {
    /// Resolved per query, like the other repositories.
    let database: @Sendable () -> any Database
    let now: @Sendable () -> Date

    init(database: @escaping @Sendable () -> any Database, now: @escaping @Sendable () -> Date = { Date() }) {
        self.database = database
        self.now = now
    }

    private func sql() throws -> any SQLDatabase {
        guard let sql = database() as? any SQLDatabase else {
            throw Abort(.internalServerError, reason: "Database does not support SQL queries")
        }
        return sql
    }

    func load(jobName: String) async throws -> Data? {
        let row = try await sql().select().column("json").from(JobStateDbItem.schema)
            .where("jobName", .equal, jobName)
            .first()
        return try row?.decode(column: "json", as: Data.self)
    }

    func save(_ json: Data, jobName: String) async throws {
        try await sql().insert(into: JobStateDbItem.schema)
            .columns("jobName", "json", "updatedAt")
            .values(SQLBind(jobName), SQLBind(json), SQLBind(now()))
            .onConflict(do: { $0.set(excludedValueOf: "json").set(excludedValueOf: "updatedAt") })
            .run()
    }
}
