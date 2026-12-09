//
//  02_AddMeasuringPointName.swift
//  HomeAutomationServer
//

import Fluent
import SQLKit
import Vapor

/// Adds the optional name of a measuring point to the property directory (glossary: Messstelle, ADR-014). `name` stays
/// `NULL` for every existing row and every property that is the only one of its type on its level. MySQL treats `NULL`s in
/// a unique key as distinct, so the key runs over the generated `nameKey` (the name, `''` for none): one property per level,
/// type and name, and still one without a name.
struct AddMeasuringPointName: AsyncMigration {
    /// Fixed like the name of `InitialSchema`: Fluent persists it, and a module move must not run the migration again.
    var name: String { "Server.AddMeasuringPointName" }

    func prepare(on database: Database) async throws {
        guard let sql = database as? any SQLDatabase else {
            throw Abort(.internalServerError, reason: "Database does not support SQL queries")
        }
        try await sql.raw("""
            ALTER TABLE \(ident: EntityDbItem.schema)
            ADD COLUMN \(ident: "name") VARCHAR(64) NULL,
            ADD COLUMN \(ident: "nameKey") VARCHAR(64) GENERATED ALWAYS AS (COALESCE(\(ident: "name"), '')) STORED NOT NULL,
            DROP INDEX \(ident: "uq_entities_owner_type"),
            ADD CONSTRAINT \(ident: "uq_entities_owner_type_name") UNIQUE (\(ident: "ownerId"), \(ident: "characteristicType"), \(ident: "nameKey"))
            """).run()
    }

    /// Only for a database without named properties: the old key allows one property per level and type.
    func revert(on database: Database) async throws {
        guard let sql = database as? any SQLDatabase else {
            throw Abort(.internalServerError, reason: "Database does not support SQL queries")
        }
        try await sql.raw("""
            ALTER TABLE \(ident: EntityDbItem.schema)
            DROP INDEX \(ident: "uq_entities_owner_type_name"),
            DROP COLUMN \(ident: "nameKey"),
            DROP COLUMN \(ident: "name"),
            ADD CONSTRAINT \(ident: "uq_entities_owner_type") UNIQUE (\(ident: "ownerId"), \(ident: "characteristicType"))
            """).run()
    }
}
