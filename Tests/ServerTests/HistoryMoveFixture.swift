//
//  HistoryMoveFixture.swift
//  HomeAutomationServer
//

import Foundation
@testable import HAHomeKitModels
@testable import HAModels
@testable import ServerKit
import SQLKit

/// A small house like the real one, with the cases of the move: a device whose entity sits in its room, one whose entity
/// still sits in the room it stood in before, a Rainbird whose zones share one entity, a window contact, and entities
/// of devices that are gone.
enum HistoryMoveFixture {
    static let base = DeviceDirectoryTests.homeKitBase

    static func service(_ type: String, name: String, mapped: CharacteristicsType?, tag: String, accessory: String) -> HomeKitInventory.Service {
        HomeKitInventory.Service(
            type: type,
            typeDescription: name,
            name: name,
            isPrimary: false,
            characteristics: [HomeKitInventory.Characteristic(type: "C",
            typeDescription: "c",
            isReadable: true,
            isNotifiable: false,
                                                              isWritable: false,
                                                              mappedType: mapped,
                                                              uniqueIdentifier: "C-\(tag)-\(accessory)-\(name)")],
            matterEndpointID: nil,
            uniqueIdentifier: "S-\(tag)-\(accessory)-\(name)")
    }

    static func accessory(_ name: String,
                          model: String,
                          services: [(String, String, CharacteristicsType?)],
                          tag: String = "1",
                          matterNodeID: String? = nil) -> HomeKitInventory.Accessory {
        HomeKitInventory.Accessory(
            name: name,
            manufacturer: "Maker",
            model: model,
            category: "Sensor",
            isReachable: true,
            services: [service("0000003E" + base, name: "Info", mapped: nil, tag: tag, accessory: name)]
                + services.map { service($0.0 + base, name: $0.1, mapped: $0.2, tag: tag, accessory: name) },
            serialNumber: "SN-\(name)",
            matterNodeID: matterNodeID,
            uniqueIdentifier: "A-\(tag)-\(name)")
    }

    static func eveMotion() -> HomeKitInventory.Accessory {
        accessory("Eve Motion", model: "Motion", services: [("00000085", "Motion", .motionSensor), ("00000096", "Battery", .batterySensor)])
    }

    static func windowContact() -> HomeKitInventory.Accessory {
        accessory("Fenster Bad", model: "Contact", services: [("00000080", "Contact", .contactSensor), ("00000096", "Battery", .batterySensor)])
    }

    static func temperatureSensor() -> HomeKitInventory.Accessory {
        accessory("Temperatur Sensor", model: "Temp", services: [("0000008A", "Temperature", .temperatureSensor), ("00000096", "Battery", .batterySensor)])
    }

    /// An Eve Thermo paired over Matter: HomeKit lists no characteristic for the valve and the offset, the server reads them
    /// as properties of the heating service.
    static func eveThermo() -> HomeKitInventory.Accessory {
        accessory("Eve Thermo", model: "Thermo", services: [("0000004A", "Thermo", .targetTemperature)], matterNodeID: "42")
    }

    static func rainbird() -> HomeKitInventory.Accessory {
        accessory("Rainbird", model: "Controller", services: (1 ... 4).map { ("000000D0", "Zone \($0)", .valve) })
    }

    /// Where the house stands today: the temperature sensor was put into the kitchen.
    static func inventory(home: String = "Zuhause") -> HomeKitInventory {
        DeviceDirectoryTests.inventory([
            ("Flur", [eveMotion()]), ("Bad", [windowContact()]), ("Küche", [temperatureSensor()]), ("Garten", [rainbird()]), ("Wohnzimmer", []), ("Schlafzimmer", [eveThermo()])
        ], home: home)
    }

    static func rows(_ inventory: HomeKitInventory) -> [MoveInventoryRow] {
        inventory.rows.map {
            MoveInventoryRow(homeName: $0.homeName,
                             roomName: $0.roomName,
                             accessoryName: $0.accessory.name,
                             serviceName: $0.service.name,
                             mappedType: $0.characteristic.mappedType?.rawValue,
                             serviceIdentifier: $0.service.uniqueIdentifier,
                             serviceType: $0.service.type,
                             matterNodeID: $0.accessory.matterNodeID)
        }
    }

    static let start = Date(timeIntervalSince1970: 1_700_000_000)
    static func day(_ offset: Double) -> Date { start.addingTimeInterval(offset * 86400) }

    static func entity(_ placeId: String,
                       _ name: String,
                       _ type: CharacteristicsType,
                       service: String? = nil,
                       from: Double = 0,
                       to: Double = 100,
                       changes: Int = 50) -> MoveEntity {
        MoveEntity(id: UUID(),
                   placeId: placeId,
                   name: name,
                   characteristicsName: service,
                   characteristicType: type.rawValue,
                   firstChange: day(from),
                   lastChange: day(to),
                   changeCount: changes)
    }

    /// The entities the production data of the house has, in miniature.
    static func entities() -> [MoveEntity] {
        [
            entity("Flur", "Eve Motion", .motionSensor, service: "Motion"),
            entity("Flur", "Eve Motion", .batterySensor, service: "Battery"),
            // The sensor stood in the hallway; the entity keeps that room, the device is in the kitchen now.
            entity("Flur", "Temperatur Sensor", .temperatureSensor, service: "Temperature", from: 10, to: 60, changes: 3500),
            // The four zones write into one row; it carries the newest service name.
            entity("Garten", "Rainbird", .valve, service: "Zone 3", changes: 800),
            // The device is gone from HomeKit.
            entity("Wohnzimmer", "Alter Sensor", .temperatureSensor, service: "Temperature", changes: 120),
            // The server-owned values.
            entity("server", "outdoor", .temperatureSensor),
            entity("server", "electricityPrice", .energyPrice),
            entity("server", "fireplace", .switcher),
            entity("server", "fireplace", .deadline),
            entity("server", "Bad", .targetTemperature),
            entity("server", "Bad/Fenster Bad", .deadline)
        ]
    }

    static func directory(_ inventory: HomeKitInventory = inventory(), at date: Date = day(100)) async throws -> DirectorySnapshot {
        let store = InMemoryDeviceDirectory()
        try await DirectorySync(store: store).sync(inventory, at: date)
        return try await store.snapshot()
    }
}

// MARK: - The old and the new schema

/// The SQL of the schema step of the migration (ticket 007) and the helper that reshapes a freshly migrated database into
/// the shape of the old production database. The move of the histories (`migrate-history`) runs on that old shape, so the
/// MySQL tests of it start from there; the schema step then brings the database to the shape `InitialSchema` creates.
extension HistoryMoveFixture {
    /// The name the unique key of the old `entities` table has in MySQL: Fluent names a unique constraint
    /// `uq:entities.placeId+entities.serviceName+entities.characteristicType`, and the MySQL dialect of SQLKit replaces every
    /// constraint name by the SHA-1 of it in hex (a name is limited to 64 characters), so
    /// `printf %s 'uq:entities.placeId+entities.serviceName+entities.characteristicType' | shasum` gives it.
    static let legacyEntityKeyName = "fc1bd1c94ecd425e2f826450435e9e5694907d46"

    /// Turns the tables a fresh `InitialSchema` created into the shape of the old production database: `entities` has the
    /// name columns `placeId`, `serviceName`, `characteristicsName` and their unique key, its level columns are nullable
    /// with a CHECK of at most one (no `ownerId`, no unique key over the level), and `journal` has the name columns
    /// `entityPlaceId`, `entityName`, `entityCharacteristicsName` with `idx_journal_kind_place_timestamp` instead of the
    /// level and owner. Nothing else differs, so the schema step below must end in the shape of a fresh database. The columns
    /// `name` and `nameKey` of `AddMeasuringPointName` stay: the model reads them, and in production that migration runs after the move.
    static let legacyShapeStatements: [String] = statements(in: #"""
        ALTER TABLE entities DROP CHECK chk_entities_one_level;
        ALTER TABLE entities DROP INDEX uq_entities_owner_type_name, DROP COLUMN ownerId;
        ALTER TABLE entities
          ADD COLUMN placeId VARCHAR(255) NOT NULL, ADD COLUMN serviceName VARCHAR(255) NOT NULL, ADD COLUMN characteristicsName VARCHAR(255) NULL,
          ADD CONSTRAINT chk_entities_one_level CHECK ((functionId IS NOT NULL) + (roomId IS NOT NULL) + (homeId IS NOT NULL) <= 1),
          ADD CONSTRAINT `fc1bd1c94ecd425e2f826450435e9e5694907d46` UNIQUE (placeId, serviceName, characteristicType);
        ALTER TABLE journal DROP INDEX idx_journal_kind_owner_timestamp;
        ALTER TABLE journal
          DROP COLUMN entityLevel, DROP COLUMN entityOwnerId,
          ADD COLUMN entityPlaceId VARCHAR(255) NULL, ADD COLUMN entityName VARCHAR(255) NULL, ADD COLUMN entityCharacteristicsName VARCHAR(255) NULL,
          ADD INDEX idx_journal_kind_place_timestamp (kind, entityPlaceId, timestamp);
        """#)

    /// The checks before the schema step: both must come back as written, or the step is not run (and `migrate-history`
    /// goes on until they do). The first counts the rows of `entities` that hang on no level (0), the second lists the
    /// (level, type) pairs that more than one row would take (no row).
    static let schemaStepChecks = #"""
        SELECT COUNT(*) AS n FROM entities WHERE functionId IS NULL AND roomId IS NULL AND homeId IS NULL;
        SELECT COALESCE(functionId, roomId, homeId) AS ownerId, characteristicType, COUNT(*) AS n FROM entities GROUP BY COALESCE(functionId, roomId, homeId), characteristicType HAVING COUNT(*) > 1;
        """#

    /// The schema step: from the old database after `migrate-history --apply` to the shape of `InitialSchema` (the journal
    /// first: it reads the name columns of `entities` that the last two statements drop).
    static let schemaStep = #"""
        -- Journal: the fireplace rows were a switch and a deadline of the room "server", now they are two types of a room.
        UPDATE journal SET entityCharacteristicType = 'fireplaceState' WHERE entityPlaceId = 'server' AND entityName = 'fireplace' AND entityCharacteristicType = 'switcher';
        UPDATE journal SET entityCharacteristicType = 'fireplaceQuestion' WHERE entityPlaceId = 'server' AND entityName = 'fireplace' AND entityCharacteristicType = 'deadline';
        -- Journal: the level and the owner of the property of a row, taken from the entity that the old names point at.
        ALTER TABLE journal ADD COLUMN entityLevel VARCHAR(16) NULL AFTER detail, ADD COLUMN entityOwnerId VARBINARY(16) NULL AFTER entityLevel;
        UPDATE journal j JOIN entities e ON e.placeId = j.entityPlaceId AND e.serviceName = j.entityName AND e.characteristicType = j.entityCharacteristicType
          SET j.entityLevel = CASE WHEN e.functionId IS NOT NULL THEN 'function' WHEN e.roomId IS NOT NULL THEN 'room' ELSE 'home' END,
              j.entityOwnerId = COALESCE(e.functionId, e.roomId, e.homeId)
          WHERE e.functionId IS NOT NULL OR e.roomId IS NOT NULL OR e.homeId IS NOT NULL;
        -- Journal: the old names and their index go, the new index serves the heating commands of a function.
        ALTER TABLE journal
          DROP INDEX idx_journal_kind_place_timestamp,
          DROP COLUMN entityPlaceId, DROP COLUMN entityName, DROP COLUMN entityCharacteristicsName,
          ADD INDEX idx_journal_kind_owner_timestamp (kind, entityOwnerId, timestamp);
        -- Entities: no names any more, exactly one level, one row per level and type.
        ALTER TABLE entities
          DROP CHECK chk_entities_one_level,
          DROP INDEX `fc1bd1c94ecd425e2f826450435e9e5694907d46`,
          DROP COLUMN placeId, DROP COLUMN serviceName, DROP COLUMN characteristicsName,
          ADD COLUMN ownerId BINARY(16) GENERATED ALWAYS AS (COALESCE(functionId, roomId, homeId)) STORED NOT NULL,
          ADD CONSTRAINT chk_entities_one_level CHECK ((functionId IS NOT NULL) + (roomId IS NOT NULL) + (homeId IS NOT NULL) = 1),
          ADD CONSTRAINT uq_entities_owner_type_name UNIQUE (ownerId, characteristicType, nameKey);
        """#

    /// The statements of a script: those that end in a semicolon at the end of a line, without the `--` comment lines.
    static func statements(in script: String) -> [String] {
        var result: [String] = []
        var current = ""
        for line in script.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("--") { continue }
            current += (current.isEmpty ? "" : "\n") + trimmed
            if trimmed.hasSuffix(";") {
                result.append(String(current.dropLast()))
                current = ""
            }
        }
        return result
    }

    static func run(_ statements: [String], on sql: any SQLDatabase) async throws {
        for statement in statements {
            try await sql.raw(SQLQueryString(statement)).run()
        }
    }

    /// Everything the schema step changes or must leave as `InitialSchema` made it: the columns (type, null, collation,
    /// default, generation), the indexes, the CHECK constraints and the foreign keys of `entities` and `journal`, one text
    /// per fact and sorted, so the old database after the step compares equal to a fresh one. The order of the columns is
    /// left out.
    static func schemaSignature(on sql: any SQLDatabase) async throws -> [String] {
        func lines(_ query: SQLQueryString) async throws -> [String] {
            try await sql.raw(query).all().map { try $0.decode(column: "v", as: String.self) }
        }
        let columns = try await lines("""
            SELECT CONCAT_WS('|', 'column', TABLE_NAME, COLUMN_NAME, COLUMN_TYPE, IS_NULLABLE, COALESCE(COLLATION_NAME, ''), COALESCE(COLUMN_DEFAULT, ''),
                             COALESCE(GENERATION_EXPRESSION, ''), COALESCE(EXTRA, '')) AS v
            FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME IN ('entities', 'journal')
            """)
        let indexes = try await lines("""
            SELECT CONCAT_WS('|', 'index', TABLE_NAME, INDEX_NAME, NON_UNIQUE, GROUP_CONCAT(COLUMN_NAME ORDER BY SEQ_IN_INDEX)) AS v
            FROM information_schema.STATISTICS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME IN ('entities', 'journal')
            GROUP BY TABLE_NAME, INDEX_NAME, NON_UNIQUE
            """)
        let checks = try await lines("""
            SELECT CONCAT_WS('|', 'check', tc.TABLE_NAME, cc.CONSTRAINT_NAME, cc.CHECK_CLAUSE) AS v
            FROM information_schema.CHECK_CONSTRAINTS cc
            JOIN information_schema.TABLE_CONSTRAINTS tc ON tc.CONSTRAINT_SCHEMA = cc.CONSTRAINT_SCHEMA AND tc.CONSTRAINT_NAME = cc.CONSTRAINT_NAME
            WHERE tc.TABLE_SCHEMA = DATABASE() AND tc.TABLE_NAME IN ('entities', 'journal')
            """)
        let keys = try await lines("""
            SELECT CONCAT_WS('|', 'foreignKey', TABLE_NAME, CONSTRAINT_NAME, COLUMN_NAME, REFERENCED_TABLE_NAME, REFERENCED_COLUMN_NAME) AS v
            FROM information_schema.KEY_COLUMN_USAGE
            WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME IN ('entities', 'journal') AND REFERENCED_TABLE_NAME IS NOT NULL
            """)
        return (columns + indexes + checks + keys).sorted()
    }
}

/// Readings the tests of the move look at: not part of the server, which reads a function by its key.
extension EntityStorageDbRepository {
    private static var testColumns: SQLQueryString {
        """
        e.\(ident: "functionId") AS \(ident: "functionId"), c.\(ident: "timestamp") AS \(ident: "timestamp")
        """
    }

    /// The whole history of a function and one type, one series whatever the room or name was at the time.
    func timestamps(ofFunction functionId: UUID, characteristicType: CharacteristicsType) async throws -> [Date] {
        try await sqlDatabase().raw("""
            SELECT \(Self.testColumns)
            FROM \(ident: EntityChangeDbItem.schema) c
            JOIN \(ident: EntityDbItem.schema) e ON e.\(ident: "id") = c.\(ident: "entityId")
            WHERE e.\(ident: "functionId") = \(bind: functionId) AND e.\(ident: "characteristicType") = \(bind: characteristicType.rawValue)
            ORDER BY c.\(ident: "timestamp"), c.\(ident: "id")
            """)
            .all()
            .map { try $0.decode(column: "timestamp", as: Date.self) }
    }

    /// What a room held (ADR-011): the changes of the devices that stood in it, taken while they stood there.
    func timestamps(inRoom roomId: UUID, characteristicType: CharacteristicsType) async throws -> [Date] {
        try await sqlDatabase().raw("""
            SELECT \(Self.testColumns)
            FROM \(ident: EntityChangeDbItem.schema) c
            JOIN \(ident: EntityDbItem.schema) e ON e.\(ident: "id") = c.\(ident: "entityId")
            JOIN \(ident: DeviceFunctionDbItem.schema) f ON f.\(ident: "id") = e.\(ident: "functionId")
            JOIN \(ident: PlacementDbItem.schema) p ON p.\(ident: "deviceId") = f.\(ident: "deviceId")
            WHERE p.\(ident: "roomId") = \(bind: roomId) AND e.\(ident: "characteristicType") = \(bind: characteristicType.rawValue)
              AND c.\(ident: "timestamp") >= p.\(ident: "startedAt") AND (p.\(ident: "endedAt") IS NULL OR c.\(ident: "timestamp") < p.\(ident: "endedAt"))
            ORDER BY c.\(ident: "timestamp"), c.\(ident: "id")
            """)
            .all()
            .map { try $0.decode(column: "timestamp", as: Date.self) }
    }
}
