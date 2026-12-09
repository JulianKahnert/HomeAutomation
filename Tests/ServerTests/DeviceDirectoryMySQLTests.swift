//
//  DeviceDirectoryMySQLTests.swift
//  HomeAutomationServer
//
//  Runs only against a throwaway MySQL, like `EntityStorageMySQLTests` (HA_TEST_MYSQL_PORT).

import Fluent
import FluentMySQLDriver
@testable import HAModels
@testable import ServerKit
import SQLKit
import XCTVapor

final class DeviceDirectoryMySQLTests: XCTestCase {
    private var app: Application!
    private let day1 = Date(timeIntervalSince1970: 1_800_000_000)
    private var day2: Date { day1.addingTimeInterval(86400) }

    override func setUp() async throws {
        guard let port = ProcessInfo.processInfo.environment["HA_TEST_MYSQL_PORT"].flatMap(Int.init) else {
            throw XCTSkip("HA_TEST_MYSQL_PORT not set")
        }
        app = try await Application.make(.testing)
        var tls = TLSConfiguration.makeClientConfiguration()
        tls.certificateVerification = .none
        app.databases.use(.mysql(hostname: "127.0.0.1", port: port, username: "u", password: "p", database: "t", tlsConfiguration: tls), as: .mysql)
        for migration in ServerMigrations.all { app.migrations.add(migration) }
        try await app.autoMigrate()
    }

    override func tearDown() async throws {
        if let app {
            try await app.autoRevert()
            try await app.asyncShutdown()
        }
    }

    private typealias Item = DeviceDirectoryTests

    func testTheDatabaseStoreHoldsWhatTheDoubleHolds() async throws {
        let first = Item.inventory([("Flur", [Item.eveMotion()]), ("Bad", [])])
        let moved = Item.inventory([("Flur", []), ("Bad", [Item.eveMotion(name: "Melder", tag: "2")])])
        let store = app.deviceDirectory
        let double = InMemoryDeviceDirectory()

        for (inventory, date) in [(first, day1), (moved, day2)] {
            try await DirectorySync(store: store).sync(inventory, at: date)
            try await DirectorySync(store: double).sync(inventory, at: date)
        }

        let stored = try await store.snapshot()
        let expected = try await double.snapshot()
        // The ids are chosen by each run; what must be equal is the shape: names, kinds, features, placements by room name.
        func shape(_ snapshot: DirectorySnapshot) -> [String] {
            let rooms = Dictionary(uniqueKeysWithValues: snapshot.rooms.map { ($0.id, $0.name) })
            return snapshot.devices.map { "device \($0.name) \($0.lastSeen.timeIntervalSince1970)" }.sorted()
                + snapshot.functions.map { "function \($0.kind.rawValue) \($0.name)" }.sorted()
                + snapshot.placements.map { "placement \(rooms[$0.roomID] ?? "?") \($0.from.timeIntervalSince1970) \($0.until?.timeIntervalSince1970 ?? 0)" }.sorted()
                + snapshot.features.values.map { $0.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",") }.sorted()
        }
        XCTAssertEqual(shape(stored), shape(expected))
        XCTAssertEqual(stored.placements.count, 2)
        XCTAssertEqual(stored.zones.first?.roomIDs.count, 2)
        XCTAssertEqual(stored.addresses.values.flatMap { $0 }.count, expected.addresses.values.flatMap { $0 }.count)

        // A second run of the same inventory writes nothing new.
        try await DirectorySync(store: store).sync(moved, at: day2)
        let again = try await store.snapshot()
        XCTAssertEqual(again, stored)
    }

    func testAnEndedPlacementCannotBeEndedAgainOrDeleted() async throws {
        let store = app.deviceDirectory
        try await DirectorySync(store: store).sync(Item.inventory([("Flur", [Item.eveMotion()])]), at: day1)
        let placement = try await store.snapshot().placements[0]

        try await store.apply(DirectoryChanges(endedPlacements: [placement.id: day2]))
        try await store.apply(DirectoryChanges(endedPlacements: [placement.id: day2.addingTimeInterval(1000)]))

        let stored = try await store.snapshot().placements
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored[0].until, day2)

        // The foreign keys are RESTRICT: a device with placements cannot be deleted.
        let sql = try XCTUnwrap(app.db as? SQLDatabase)
        do {
            try await sql.raw("DELETE FROM devices").run()
            XCTFail("a device with placements must not be deletable")
        } catch {}
    }

    func testTheTextTablesAreBinary() async throws {
        let sql = try XCTUnwrap(app.db as? SQLDatabase)
        let rows = try await sql.raw("""
            SELECT TABLE_NAME AS v FROM information_schema.TABLES
            WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME IN ('homes','rooms','zones','devices','deviceFunctions','directoryFeatures','directoryAddresses')
            AND TABLE_COLLATION <> 'utf8mb4_0900_bin'
            """).all()
        XCTAssertTrue(rows.isEmpty)
    }
}

/// A database that already ran the migration under its old module-qualified name must not run it again.
final class MigrationNameMySQLTests: XCTestCase {
    func testARecordedLegacyNameCountsAsDone() async throws {
        guard let port = ProcessInfo.processInfo.environment["HA_TEST_MYSQL_PORT"].flatMap(Int.init) else {
            throw XCTSkip("HA_TEST_MYSQL_PORT not set")
        }
        let app = try await Application.make(.testing)
        var tls = TLSConfiguration.makeClientConfiguration()
        tls.certificateVerification = .none
        app.databases.use(.mysql(hostname: "127.0.0.1", port: port, username: "u", password: "p", database: "t", tlsConfiguration: tls), as: .mysql)
        for migration in ServerMigrations.all { app.migrations.add(migration) }
        do {
            try await app.autoMigrate()
            // Simulate production: the table exists and holds the old row (and the migrations since). A second run must be a no-op.
            let sql = try XCTUnwrap(app.db as? any SQLDatabase)
            let rows = try await sql.raw("SELECT name FROM _fluent_migrations").all(decodingColumn: "name", as: String.self)
            XCTAssertEqual(rows.sorted(), ["Server.AddMeasuringPointName", "Server.InitialSchema"])
            try await app.autoMigrate()
            try await app.autoRevert()
        } catch {
            try? await app.autoRevert()
            try await app.asyncShutdown()
            throw error
        }
        try await app.asyncShutdown()
    }
}
