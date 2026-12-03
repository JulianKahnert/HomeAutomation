//
//  JournalDbRepository.swift
//  HomeAutomationServer
//

import Fluent
import Foundation
import HAModels
import SQLKit
import Vapor

struct JournalDbRepository: JournalStore {
    /// Resolved per query, see `EntityStorageDbRepository.database`.
    let database: @Sendable () -> any Database

    private func entries(_ kind: JournalKind) -> QueryBuilder<JournalDbItem> {
        JournalDbItem.query(on: database()).filter(\.$kind == kind.rawValue)
    }

    // MARK: - runs

    func add(_ run: AutomationRun) async throws {
        try await JournalDbItem(run).create(on: database())
    }

    func finish(_ id: UUID, outcome: AutomationRun.Outcome, endedAt: Date, errorDescription: String?) async throws {
        try await entries(.run)
            .filter(\.$id == id)
            .set(\.$outcome, to: outcome.rawValue)
            .set(\.$endedAt, to: endedAt)
            .set(\.$errorDescription, to: errorDescription)
            .update()
    }

    func runs(for automationName: String, startDate: Date?, endDate: Date?, limit: Int) async throws -> [AutomationRun] {
        var query = entries(.run).filter(\.$title == automationName)
        if let startDate {
            query = query.filter(\.$timestamp >= startDate)
        }
        if let endDate {
            query = query.filter(\.$timestamp < endDate)
        }
        return try await query
            .sort(\.$timestamp, .descending)
            .limit(limit)
            .all()
            .map { try $0.toRun() }
    }

    func latestRuns(since date: Date, limit: Int) async throws -> [AutomationRun] {
        try await entries(.run)
            .filter(\.$timestamp >= date)
            .sort(\.$timestamp, .descending)
            .limit(limit)
            .all()
            .map { try $0.toRun() }
    }

    func latestRunPerAutomation() async throws -> [String: AutomationRun] {
        let names = try await entries(.run).unique().all(\.$title)
        var result: [String: AutomationRun] = [:]
        for name in names {
            result[name] = try await runs(for: name, startDate: nil, endDate: nil, limit: 1).first
        }
        return result
    }

    func markRunningAsInterrupted() async throws {
        try await entries(.run)
            .filter(\.$outcome == AutomationRun.Outcome.running.rawValue)
            .set(\.$outcome, to: AutomationRun.Outcome.interrupted.rawValue)
            .update()
    }

    // MARK: - commands

    func addCommand(_ command: ActionLogItem) async throws {
        try await JournalDbItem(command).create(on: database())
    }

    func setCommandStatus(_ id: UUID, to status: ActionLogItem.Status) async throws {
        try await entries(.command)
            .filter(\.$id == id)
            .set(\.$status, to: status.rawValue)
            .update()
    }

    func commands(limit: Int?, runId: UUID?) async throws -> [ActionLogItem] {
        var query = entries(.command)
        if let runId {
            query = query.filter(\.$runId == runId)
        }
        query = query.sort(\.$timestamp, .descending)
        if let limit {
            query = query.limit(limit)
        }
        return try await query.all().map { try $0.toCommand() }
    }

    func heatingWrites(functions: Set<FunctionID>, startDate: Date?, endDate: Date?) async throws -> [ActionLogItem] {
        guard !functions.isEmpty else { return [] }
        var query = entries(.command)
            .filter(\.$entityLevel == PropertyOwner.Level.function.rawValue)
            .filter(\.$entityOwnerId ~~ functions.map(\.raw))
            .filter(\.$reason != nil)
            .filter(\.$commandValue != nil)
            .filter(\.$status == ActionLogItem.Status.executed.rawValue)
        if let startDate {
            query = query.filter(\.$timestamp >= startDate)
        }
        if let endDate {
            query = query.filter(\.$timestamp < endDate)
        }
        return try await query.sort(\.$timestamp, .ascending).all().map { try $0.toCommand() }
    }

    func heatingWritesPage(functions: Set<FunctionID>, start: Date, end: Date, after: (timestamp: Date, id: UUID)?, limit: Int) async throws -> [ActionLogItem] {
        guard !functions.isEmpty else { return [] }
        var query = entries(.command)
            .filter(\.$entityLevel == PropertyOwner.Level.function.rawValue)
            .filter(\.$entityOwnerId ~~ functions.map(\.raw))
            .filter(\.$reason != nil)
            .filter(\.$commandValue != nil)
            .filter(\.$status == ActionLogItem.Status.executed.rawValue)
            .filter(\.$timestamp >= start)
            .filter(\.$timestamp < end)
        if let after {
            // After the cursor in the order (timestamp, id); the bound date is exact to the microsecond, see `Microseconds`.
            let bound = Microseconds.bound(Microseconds.count(of: after.timestamp))
            query = query.group(.or) { newer in
                newer.filter(\.$timestamp > bound)
                newer.group(.and) { tied in
                    tied.filter(\.$timestamp == bound)
                    tied.filter(\.$id > after.id)
                }
            }
        }
        return try await query.sort(\.$timestamp, .ascending).sort(\.$id, .ascending).limit(limit).all().map { try $0.toCommand() }
    }

    func lastHeatingWrites() async throws -> [ActionLogItem] {
        let radiators = try await entries(.command)
            .filter(\.$reason != nil)
            .filter(\.$commandValue != nil)
            .filter(\.$status == ActionLogItem.Status.executed.rawValue)
            .filter(\.$entityLevel == PropertyOwner.Level.function.rawValue)
            .field(\.$entityOwnerId)
            .unique()
            .all()
        var commands: [ActionLogItem] = []
        for radiator in radiators {
            guard let ownerId = radiator.entityOwnerId else { continue }
            let last = try await entries(.command)
                .filter(\.$entityLevel == PropertyOwner.Level.function.rawValue)
                .filter(\.$entityOwnerId == ownerId)
                .filter(\.$reason != nil)
                .filter(\.$commandValue != nil)
                .filter(\.$status == ActionLogItem.Status.executed.rawValue)
                .sort(\.$timestamp, .descending)
                .first()
            if let last { commands.append(try last.toCommand()) }
        }
        return commands
    }

    // MARK: - pushes

    func addPush(_ push: JournalPush) async throws {
        try await JournalDbItem(push).create(on: database())
    }

    func pushes(runId: UUID?) async throws -> [JournalPush] {
        var query = entries(.push)
        if let runId {
            query = query.filter(\.$runId == runId)
        }
        return try await query.sort(\.$timestamp, .descending).all().map { try $0.toPush() }
    }

    // MARK: - cleanup

    /// Command entries with a heating reason stay for good (the last command of every radiator survives).
    /// One batched delete per kind, each an exact range on `idx_journal_kind_timestamp`: a statement locks only its
    /// batch, and no statement scans the whole table.
    func deleteEntries(olderThan date: Date) async throws {
        guard let sql = database() as? any SQLDatabase else {
            throw Abort(.internalServerError, reason: "Database does not support SQL queries")
        }
        let table = JournalDbItem.schema
        for kind in [JournalKind.run, .push] {
            try await sql.deleteInBatches(from: table, where: "\(ident: "kind") = \(bind: kind.rawValue) AND \(ident: "timestamp") < \(bind: date)", batchSize: Self.deleteBatchSize)
        }
        // The heating commands that stay do not keep the loop running: the probe carries the same filter.
        try await sql.deleteInBatches(from: table, where: "\(ident: "kind") = \(bind: JournalKind.command.rawValue) AND \(ident: "timestamp") < \(bind: date) AND \(ident: "reason") IS NULL", batchSize: Self.deleteBatchSize)
    }

    static let deleteBatchSize = 5_000
}
