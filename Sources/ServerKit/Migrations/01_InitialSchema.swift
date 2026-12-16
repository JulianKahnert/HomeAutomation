//
//  01_InitialSchema.swift
//  HomeAutomationServer
//

import Fluent
import SQLKit
import Vapor

/// The migrations of the server, in order. A new database starts from the one initial schema;
/// the data of an old database is moved over by a separate script, never by a migration.
enum ServerMigrations {
    static var all: [any Migration] { [InitialSchema()] }
}

/// Creates every table the server uses. The final schema is documented in `docs/database-schema.md`.
///
/// Key lengths: an index key may be 3072 bytes in InnoDB (DYNAMIC row format); a utf8mb4 character counts 4 bytes.
/// The code columns (`kind`, `status`, `origin`, …) are short on purpose, so the journal indexes stay far below it.
/// The narrow integer types are spelled out because Fluent maps `.int8`/`.uint8` to INT on MySQL.
/// Every table with text columns gets the binary collation `utf8mb4_0900_bin`: names compare exactly as Swift does.
struct InitialSchema: AsyncMigration {
    /// Fluent persists this name in `_fluent_migrations` and its default is module-qualified (`String(reflecting:)`).
    /// The type used to live in the module `Server`; production already holds the row `Server.InitialSchema`.
    /// Keep the name fixed: a module move or rename must not change it, or Fluent runs the migration again.
    var name: String { "Server.InitialSchema" }

    /// The tables with text columns; they are converted to a binary collation.
    private static let textTables = [
        DeviceToken.schema, JobStateDbItem.schema, WeatherHour.schema, EntityDbItem.schema, EntityChangeDbItem.schema, JournalDbItem.schema,
        HomekitInventoryDbItem.schema, HomekitInventoryZoneDbItem.schema,
        HomeDbItem.schema, RoomDbItem.schema, ZoneDbItem.schema, DeviceDbItem.schema, DeviceFunctionDbItem.schema,
        DirectoryFeatureDbItem.schema, DirectoryAddressDbItem.schema
    ]
    /// In the order they are dropped: the referencing tables first.
    private static let tables = [
        EntityHourlyAggregate.schema, EntityChangeDbItem.schema, EntityDbItem.schema,
        PlacementDbItem.schema, DirectoryAddressDbItem.schema, DirectoryFeatureDbItem.schema, DeviceFunctionDbItem.schema,
        DeviceDbItem.schema, ZoneRoomDbItem.schema, ZoneDbItem.schema, RoomDbItem.schema, HomeDbItem.schema,
        DeviceToken.schema, ConfigItem.schema, JobStateDbItem.schema, WeatherHour.schema, JournalDbItem.schema, HomekitInventoryDbItem.schema, HomekitInventoryZoneDbItem.schema
    ]

    func prepare(on database: Database) async throws {
        guard let sql = database as? any SQLDatabase else {
            throw Abort(.internalServerError, reason: "Database does not support SQL queries")
        }

        try await database.schema(DeviceToken.schema)
            .id()
            .field("deviceName", .string, .required)
            .field("tokenString", .custom("VARCHAR(500)"), .required)
            .field("tokenType", .custom("VARCHAR(32)"), .required)
            .field("activityType", .string)
            .field("createdAt", .datetime)
            .field("updatedAt", .datetime)
            .create()

        try await database.schema(ConfigItem.schema)
            .id()
            // `.data` maps to MySQL BLOB, capped at 64 KB; configs may be larger.
            .field("json", .custom("LONGBLOB"), .required)
            .field("updatedAt", .datetime)
            .create()

        try await database.schema(JobStateDbItem.schema)
            .field("jobName", .custom("VARCHAR(\(JobStateDbItem.nameWidth))"), .required)
            .field("json", .custom("LONGBLOB"), .required)
            .field("updatedAt", .datetime, .required)
            .compositeIdentifier(over: "jobName")
            .create()

        try await database.schema(WeatherHour.schema)
            .field("locationKey", .custom("VARCHAR(64)"), .required)
            .field("hour", .datetime, .required)
            .field("fetchedAt", .datetime, .required)
            .field("temperature2mC", .double)
            .field("apparentTemperatureC", .double)
            .field("relativeHumidity2mPercent", .custom("TINYINT UNSIGNED"))
            .field("dewPoint2mC", .double)
            .field("precipitationMm", .double)
            .field("cloudCoverPercent", .custom("TINYINT UNSIGNED"))
            .field("windSpeed10mKmh", .double)
            .field("windDirection10mDeg", .custom("SMALLINT UNSIGNED"))
            .field("shortwaveRadiationWm2", .double)
            .field("directRadiationWm2", .double)
            .field("diffuseRadiationWm2", .double)
            .field("directNormalIrradianceWm2", .double)
            .field("sunshineDurationS", .double)
            .field("isDay", .bool)
            .compositeIdentifier(over: "locationKey", "hour")
            .create()

        try await database.schema(EntityDbItem.schema)
            .id()
            .field("characteristicType", .string, .required)
            .field("lastReport", .datetime)
            .create()

        try await database.schema(EntityHourlyAggregate.schema)
            .field("entityId", .uuid, .required, .references(EntityDbItem.schema, "id", onDelete: .restrict))
            .field("hourStart", .datetime, .required)
            .field("minValue", .double, .required)
            .field("meanValue", .double, .required)
            .field("maxValue", .double, .required)
            .field("lastValue", .double, .required)
            .field("valueCount", .int, .required)
            .compositeIdentifier(over: "entityId", "hourStart")
            .create()

        // An auto-increment BIGINT key appends new rows at the end of the clustered index; a random UUID would
        // insert into the middle of the biggest table. The foreign key is added below, after the index it uses.
        try await database.schema(EntityChangeDbItem.schema)
            .field(.id, .int64, .identifier(auto: true))
            .field("entityId", .uuid, .required)
            .field("timestamp", .datetime, .required)
            .field("number", .double)
            .field("text", .string)
            .field("origin", .custom("VARCHAR(32)"), .required, .sql(.default("homekit")))
            .create()

        try await database.schema(JournalDbItem.schema)
            .id()
            .field("kind", .custom("VARCHAR(16)"), .required)
            .field("timestamp", .datetime, .required)
            .field("runId", .uuid)
            .field("title", .string, .required)
            .field("detail", .custom("VARCHAR(1000)"), .required)
            // The property of the row: the level it hangs on, the id of that level and its type.
            .field("entityLevel", .custom("VARCHAR(16)"))
            .field("entityOwnerId", .uuid)
            .field("entityCharacteristicType", .string)
            .field("triggerKind", .custom("VARCHAR(32)"))
            .field("outcome", .custom("VARCHAR(32)"))
            .field("endedAt", .datetime)
            .field("errorDescription", .custom("TEXT"))
            .field("status", .custom("VARCHAR(32)"))
            .field("reason", .custom("VARCHAR(32)"))
            .field("pushId", .string)
            .field("commandValue", .double)
            .create()

        // The inventory is replaced as a whole with each snapshot of the adapter, so it has no unique key.
        try await database.schema(HomekitInventoryDbItem.schema)
            .field(.id, .int64, .identifier(auto: true))
            .field("homeName", .string, .required)
            .field("roomName", .string, .required)
            .field("accessoryName", .string, .required)
            .field("accessoryCategory", .string, .required)
            .field("isReachable", .bool, .required)
            .field("manufacturer", .string)
            .field("model", .string)
            .field("serviceType", .custom("VARCHAR(64)"), .required)
            .field("serviceTypeDescription", .string, .required)
            .field("serviceName", .string, .required)
            .field("isPrimaryService", .bool, .required)
            .field("characteristicType", .custom("VARCHAR(64)"), .required)
            .field("characteristicDescription", .string, .required)
            .field("mappedType", .custom("VARCHAR(32)"))
            .field("isReadable", .bool, .required)
            .field("isNotifiable", .bool, .required)
            .field("isWritable", .bool, .required)
            .field("value", .string)
            .field("homeIdentifier", .custom("VARCHAR(64)"))
            .field("roomIdentifier", .custom("VARCHAR(64)"))
            .field("accessoryIdentifier", .custom("VARCHAR(64)"))
            .field("serialNumber", .string)
            .field("matterNodeID", .custom("VARCHAR(64)"))
            .field("serviceIdentifier", .custom("VARCHAR(64)"))
            .field("matterEndpointID", .custom("VARCHAR(64)"))
            .field("characteristicIdentifier", .custom("VARCHAR(64)"))
            .field("format", .custom("VARCHAR(32)"))
            .field("units", .custom("VARCHAR(32)"))
            .field("minimumValue", .double)
            .field("maximumValue", .double)
            .field("stepValue", .double)
            .field("syncedAt", .datetime, .required)
            .create()

        // One row per room of a zone (a zone without rooms: one row with a NULL room); replaced with the inventory.
        try await database.schema(HomekitInventoryZoneDbItem.schema)
            .field(.id, .int64, .identifier(auto: true))
            .field("homeIdentifier", .custom("VARCHAR(64)"))
            .field("zoneIdentifier", .custom("VARCHAR(64)"))
            .field("zoneName", .string, .required)
            .field("roomIdentifier", .custom("VARCHAR(64)"))
            .field("syncedAt", .datetime, .required)
            .create()

        try await createDirectoryTables(on: database)
        try await addEntityLevels(on: database, sql: sql)

        for table in Self.textTables {
            try await sql.raw("ALTER TABLE \(ident: table) CONVERT TO CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_bin").run()
        }

        let indexes: [(name: String, table: String, columns: [String])] = [
            ("idx_entityChanges_entity_timestamp", EntityChangeDbItem.schema, ["entityId", "timestamp"]),
            // Covers the daily count of rows per entity without reading the table.
            ("idx_entityChanges_timestamp_entity", EntityChangeDbItem.schema, ["timestamp", "entityId"]),
            ("idx_journal_kind_timestamp", JournalDbItem.schema, ["kind", "timestamp"]),
            ("idx_journal_runId", JournalDbItem.schema, ["runId"]),
            ("idx_journal_kind_title_timestamp", JournalDbItem.schema, ["kind", "title", "timestamp"]),
            ("idx_journal_kind_owner_timestamp", JournalDbItem.schema, ["kind", "entityOwnerId", "timestamp"]),
            // "Which characteristics of a mapped type does HomeKit have".
            ("idx_homekitInventory_mappedType_room_accessory", HomekitInventoryDbItem.schema, ["mappedType", "roomName", "accessoryName"]),
            // "Where did this device stand" and "which devices stand in this room now".
            ("idx_placements_device_startedAt", PlacementDbItem.schema, ["deviceId", "startedAt"]),
            ("idx_placements_room_endedAt", PlacementDbItem.schema, ["roomId", "endedAt"]),
            ("idx_deviceFunctions_device", DeviceFunctionDbItem.schema, ["deviceId"]),
            ("idx_directoryAddresses_owner", DirectoryAddressDbItem.schema, ["ownerId"]),
            ("idx_directoryAddresses_identifier", DirectoryAddressDbItem.schema, ["identifier"])
        ]
        for index in indexes {
            let builder = sql.create(index: index.name).on(index.table)
            for column in index.columns {
                builder.column(column)
            }
            try await builder.run()
        }

        // The foreign key uses `idx_entityChanges_entity_timestamp`, so MySQL creates no extra index for it. RESTRICT:
        // the app never deletes an entity, and a manual delete must not cascade over years of rows in one statement.
        try await sql.raw("""
            ALTER TABLE \(ident: EntityChangeDbItem.schema)
            ADD CONSTRAINT \(ident: "fk_entityChanges_entityId") FOREIGN KEY (\(ident: "entityId"))
            REFERENCES \(ident: EntityDbItem.schema) (\(ident: "id")) ON DELETE RESTRICT
            """).run()
        // A row with neither a number nor a text is meaningless (MySQL 8.0.16+ enforces CHECK).
        try await sql.raw("""
            ALTER TABLE \(ident: EntityChangeDbItem.schema)
            ADD CONSTRAINT \(ident: "chk_entityChanges_value") CHECK (\(ident: "number") IS NOT NULL OR \(ident: "text") IS NOT NULL)
            """).run()
    }

    /// The level an entity's history hangs on (ADR-011): a function, a room or a home, exactly one. Added after the
    /// directory tables because it references them. `ownerId` is generated from the three and carries the unique key with
    /// the characteristic type and the optional measuring point name (ADR-014): one property per level, type and name. `name` stays
    /// `NULL` for a property that is the only one of its type on its level; MySQL treats `NULL`s in a unique key as distinct, so
    /// the key runs over the generated `nameKey` (the name, `''` for none). The SQL for an existing database is in the migration plan,
    /// the one for `name` in `scripts/migrations/add-measuring-point-name.sql`.
    private func addEntityLevels(on database: Database, sql: any SQLDatabase) async throws {
        try await database.schema(EntityDbItem.schema)
            .field("functionId", .uuid, .references(DeviceFunctionDbItem.schema, "id", onDelete: .restrict))
            .field("roomId", .uuid, .references(RoomDbItem.schema, "id", onDelete: .restrict))
            .field("homeId", .uuid, .references(HomeDbItem.schema, "id", onDelete: .restrict))
            .update()
        try await sql.raw("""
            ALTER TABLE \(ident: EntityDbItem.schema)
            ADD COLUMN \(ident: "ownerId") BINARY(16) GENERATED ALWAYS AS (COALESCE(\(ident: "functionId"), \(ident: "roomId"), \(ident: "homeId"))) STORED NOT NULL,
            ADD COLUMN \(ident: "name") VARCHAR(64) NULL,
            ADD COLUMN \(ident: "nameKey") VARCHAR(64) GENERATED ALWAYS AS (COALESCE(\(ident: "name"), '')) STORED NOT NULL,
            ADD CONSTRAINT \(ident: "chk_entities_one_level")
            CHECK ((\(ident: "functionId") IS NOT NULL) + (\(ident: "roomId") IS NOT NULL) + (\(ident: "homeId") IS NOT NULL) = 1),
            ADD CONSTRAINT \(ident: "uq_entities_owner_type_name") UNIQUE (\(ident: "ownerId"), \(ident: "characteristicType"), \(ident: "nameKey"))
            """).run()
    }

    /// The device directory: home, zones, rooms, devices, functions, their features and
    /// addresses, and the placements. Nothing references the tables above; they live next to the entity key.
    private func createDirectoryTables(on database: Database) async throws {
        try await database.schema(HomeDbItem.schema)
            .id()
            .field("name", .string, .required)
            .create()

        try await database.schema(RoomDbItem.schema)
            .id()
            .field("homeId", .uuid, .required, .references(HomeDbItem.schema, "id", onDelete: .restrict))
            .field("name", .string, .required)
            .unique(on: "homeId", "name")
            .create()

        try await database.schema(ZoneDbItem.schema)
            .id()
            .field("homeId", .uuid, .required, .references(HomeDbItem.schema, "id", onDelete: .restrict))
            .field("name", .string, .required)
            .unique(on: "homeId", "name")
            .create()

        try await database.schema(ZoneRoomDbItem.schema)
            .field(.id, .int64, .identifier(auto: true))
            .field("zoneId", .uuid, .required, .references(ZoneDbItem.schema, "id", onDelete: .restrict))
            .field("roomId", .uuid, .required, .references(RoomDbItem.schema, "id", onDelete: .restrict))
            .unique(on: "zoneId", "roomId")
            .create()

        try await database.schema(DeviceDbItem.schema)
            .id()
            .field("homeId", .uuid, .required, .references(HomeDbItem.schema, "id", onDelete: .restrict))
            .field("name", .string, .required)
            .field("manufacturer", .string)
            .field("model", .string)
            .field("category", .string, .required)
            .field("firstSeen", .datetime, .required)
            .field("lastSeen", .datetime, .required)
            .create()

        try await database.schema(DeviceFunctionDbItem.schema)
            .id()
            // NULL for an orphaned function: the history of a service whose device is gone.
            .field("deviceId", .uuid, .references(DeviceDbItem.schema, "id", onDelete: .restrict))
            .field("kind", .custom("VARCHAR(32)"), .required)
            .field("name", .string, .required)
            .field("lastSeen", .datetime, .required)
            .create()

        // Features and addresses belong to a device or a function; the owner is one column for both, so there is no foreign key.
        try await database.schema(DirectoryFeatureDbItem.schema)
            .field(.id, .int64, .identifier(auto: true))
            .field("ownerId", .uuid, .required)
            .field("name", .custom("VARCHAR(32)"), .required)
            .field("value", .string, .required)
            .unique(on: "ownerId", "name")
            .create()

        try await database.schema(DirectoryAddressDbItem.schema)
            .field(.id, .int64, .identifier(auto: true))
            .field("ownerId", .uuid, .required)
            .field("level", .custom("VARCHAR(16)"), .required)
            .field("identifier", .custom("VARCHAR(64)"), .required)
            .field("characteristicType", .custom("VARCHAR(64)"))
            .create()

        // Placements are never deleted: RESTRICT on both references, and the table has no delete in the app.
        try await database.schema(PlacementDbItem.schema)
            .id()
            .field("deviceId", .uuid, .required, .references(DeviceDbItem.schema, "id", onDelete: .restrict))
            .field("roomId", .uuid, .required, .references(RoomDbItem.schema, "id", onDelete: .restrict))
            .field("startedAt", .datetime, .required)
            .field("endedAt", .datetime)
            .create()
    }

    func revert(on database: Database) async throws {
        for table in Self.tables {
            try await database.schema(table).delete()
        }
    }
}
