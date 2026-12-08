//
//  HistoryMoveStore.swift
//  HomeAutomationServer
//

import Fluent
import Foundation
import SQLKit
import Vapor

/// Reads what the move needs and writes its result. It runs on the schema of the old keys (`entities` still has the name
/// columns `placeId`, `serviceName` and `characteristicsName`, which are read with SQL: the model does not know them) and
/// before the SQL that drops them. The only writes: the level columns of `entities` (once, never over an assigned row; the
/// fireplace rows also get their new characteristic type), the beginning of a placement (only earlier) and inserted, already ended placements. No `entityChanges`
/// or aggregate row is touched, and nothing is deleted.
struct HistoryMoveStore: Sendable {
    let database: @Sendable () -> any Database

    private func sql() throws -> any SQLDatabase {
        guard let sql = database() as? any SQLDatabase else { throw Abort(.internalServerError, reason: "Database does not support SQL queries") }
        return sql
    }

    /// Fails with a hint when the columns of the move are missing (an old database without the SQL of the migration plan).
    func requireColumns() async throws {
        do {
            _ = try await sql().raw("SELECT \(ident: "functionId"), \(ident: "roomId"), \(ident: "homeId") FROM \(ident: EntityDbItem.schema) LIMIT 0").all()
        } catch {
            throw Abort(.internalServerError, reason: "entities has no functionId, roomId and homeId yet: run the SQL of the migration plan first. \(error)")
        }
    }

    /// The entities that hang on no level yet, with the span of their history.
    func entitiesToMove() async throws -> [MoveEntity] {
        try await sql().raw("""
            SELECT e.\(ident: "id") AS \(ident: "id"), e.\(ident: "placeId") AS \(ident: "placeId"), e.\(ident: "serviceName") AS \(ident: "serviceName"),
                   e.\(ident: "characteristicsName") AS \(ident: "characteristicsName"), e.\(ident: "characteristicType") AS \(ident: "characteristicType"),
                   s.\(ident: "firstChange") AS \(ident: "firstChange"), s.\(ident: "lastChange") AS \(ident: "lastChange"), s.\(ident: "changeCount") AS \(ident: "changeCount")
            FROM \(ident: EntityDbItem.schema) e
            LEFT JOIN (SELECT \(ident: "entityId"), MIN(\(ident: "timestamp")) AS \(ident: "firstChange"), MAX(\(ident: "timestamp")) AS \(ident: "lastChange"),
                              COUNT(*) AS \(ident: "changeCount")
                       FROM \(ident: EntityChangeDbItem.schema) GROUP BY \(ident: "entityId")) s ON s.\(ident: "entityId") = e.\(ident: "id")
            WHERE e.\(ident: "functionId") IS NULL AND e.\(ident: "roomId") IS NULL AND e.\(ident: "homeId") IS NULL
            """)
            .all()
            .map { row in
                MoveEntity(id: try row.decode(column: "id", as: UUID.self),
                           placeId: try row.decode(column: "placeId", as: String.self),
                           name: try row.decode(column: "serviceName", as: String.self),
                           characteristicsName: try row.decode(column: "characteristicsName", as: String?.self),
                           characteristicType: try row.decode(column: "characteristicType", as: String.self),
                           firstChange: try row.decode(column: "firstChange", as: Date?.self),
                           lastChange: try row.decode(column: "lastChange", as: Date?.self),
                           changeCount: try row.decode(column: "changeCount", as: Int?.self) ?? 0)
            }
    }

    func inventory() async throws -> [MoveInventoryRow] {
        try await HomekitInventoryDbItem.query(on: database()).all().map {
            MoveInventoryRow(homeName: $0.homeName,
                             roomName: $0.roomName,
                             accessoryName: $0.accessoryName,
                             serviceName: $0.serviceName,
                             mappedType: $0.mappedType,
                             serviceIdentifier: $0.serviceIdentifier,
                             serviceType: $0.serviceType,
                             matterNodeID: $0.matterNodeID)
        }
    }

    /// Applies the plan in one transaction: all or nothing. Returns the number of entities that got a level.
    @discardableResult
    func apply(_ plan: HistoryMovePlan) async throws -> Int {
        try await database().transaction { database in
            var moved = 0
            // The functions without a device first: their entities point at them.
            for orphaned in plan.orphanedFunctions where try await DeviceFunctionDbItem.find(orphaned.function.id, on: database) == nil {
                try await DeviceFunctionDbItem(orphaned.function).create(on: database)
            }
            for assignment in plan.assignments {
                let query = EntityDbItem.query(on: database).filter(\.$id == assignment.entity.id)
                    .filter(\.$functionId == nil).filter(\.$roomId == nil).filter(\.$homeId == nil)
                // Only an entity that still had no level counts as moved.
                guard try await query.count() > 0 else { continue }
                switch assignment.target {
                case .function(let id): try await query.set(\.$functionId, to: id).update()
                case .room(let id): try await query.set(\.$roomId, to: id).update()
                case .home(let id): try await query.set(\.$homeId, to: id).update()
                }
                if assignment.characteristicType != assignment.entity.characteristicType {
                    try await EntityDbItem.query(on: database).filter(\.$id == assignment.entity.id).set(\.$characteristicType, to: assignment.characteristicType).update()
                }
                moved += 1
            }
            for (placement, start) in plan.placements.startMoves.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
                try await PlacementDbItem.query(on: database).filter(\.$id == placement).filter(\.$startedAt > start).set(\.$startedAt, to: start).update()
            }
            for placement in plan.placements.inserts {
                try await PlacementDbItem(placement).create(on: database)
            }
            return moved
        }
    }
}
