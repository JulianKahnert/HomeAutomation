//
//  InventoryImportMySQLTests.swift
//  HomeAutomationServer
//
//  Runs only against a throwaway MySQL, like `EntityStorageMySQLTests` (HA_TEST_MYSQL_PORT).

import Fluent
import FluentMySQLDriver
@testable import HAHomeKitModels
@testable import HAModels
@testable import ServerKit
import XCTVapor

final class InventoryImportMySQLTests: XCTestCase {
    private var app: Application!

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

    func testTheImportStoresTheInventoryAndBuildsTheDirectory() async throws {
        let inventory = HomeKitInventory.sampleForImport
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("inventory-\(UUID().uuidString).json").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        try InventoryDump.write(inventory, to: path)

        _ = try await InventoryImportCommand.importFile(path, into: app)

        let rows = try await HomekitInventoryDbItem.query(on: app.db).count()
        XCTAssertGreaterThan(rows, 0)
        let directory = try await app.deviceDirectory.snapshot()
        XCTAssertEqual(directory.devices.count, inventory.homes.flatMap(\.rooms).flatMap(\.accessories).count)
        XCTAssertEqual(directory.placements.filter { $0.until == nil }.count, directory.devices.count)
    }

    /// The copy case: old rows (new columns NULL), `--from-table`, then a handshake with serial numbers.
    func testFromTableUsesOldRowsAndLeavesTheTable() async throws {
        let syncedAt = Date(timeIntervalSince1970: 1_700_000_000)
        try await app.homekitInventoryRepository.replace(with: HomeKitInventory.sampleForImport, syncedAt: syncedAt)
        let before = try await HomekitInventoryDbItem.query(on: app.db).count()

        let result = try await InventoryImportCommand.importTable(into: app)

        XCTAssertEqual(result?.syncedAt, syncedAt)
        let after = try await HomekitInventoryDbItem.query(on: app.db).all()
        XCTAssertEqual(after.count, before)
        XCTAssertTrue(after.allSatisfy { $0.syncedAt == syncedAt })
        let directory = try await app.deviceDirectory.snapshot()
        let devices = Set(directory.devices.map(\.id))
        XCTAssertEqual(devices.count, 2)  // Fenster and Kamera; Lampe has no characteristic, so no row

        var current = HomeKitInventory.sampleForImport
        for roomIndex in current.homes[0].rooms.indices {
            for accessoryIndex in current.homes[0].rooms[roomIndex].accessories.indices { current.homes[0].rooms[roomIndex].accessories[accessoryIndex].serialNumber = "SN\(roomIndex)\(accessoryIndex)" }
        }
        try await DirectorySync(store: app.deviceDirectory).sync(current, at: syncedAt.addingTimeInterval(86400))
        let later = try await app.deviceDirectory.snapshot()
        XCTAssertTrue(devices.isSubset(of: Set(later.devices.map(\.id))))
        XCTAssertEqual(later.devices.count, 3)  // only Lampe (no row in the old table) is new
    }
}

extension HomeKitInventory {
    static var sampleForImport: HomeKitInventory { HomekitInventoryTests.sample }
}
