//
//  HistoryMoveMySQLTests.swift
//  HomeAutomationServer
//
//  Runs only against a throwaway MySQL, like `EntityStorageMySQLTests` (HA_TEST_MYSQL_PORT).

import Fluent
import FluentMySQLDriver
@testable import HAModels
@testable import ServerKit
import SQLKit
import XCTVapor

/// The move of the histories against real MySQL, with data shaped like production: many changes per entity, a history
/// that mixes the Rainbird zones, a sensor whose entity still names its old room, orphans and the server-owned values.
/// The database starts in the shape of the old production schema (`HistoryMoveFixture.legacyShapeStatements`):
/// `migrate-history` runs on it, the schema step of the migration (`HistoryMoveFixture.schemaStep`) comes after it.
final class HistoryMoveMySQLTests: XCTestCase {
    private typealias Fixture = HistoryMoveFixture
    private var app: Application!
    private var inventory = Fixture.inventory()
    private var entities: [LegacyEntity] = []
    /// What `InitialSchema` made of `entities` and `journal`, taken before the database was reshaped into the old one.
    private var freshShape: [String] = []

    /// A row of `entities` as the old schema had it: the names are columns the model does not know.
    private struct LegacyEntity {
        let id: UUID
        let placeId: String
        let name: String
        let service: String?
        let type: CharacteristicsType
    }

    private var sql: any SQLDatabase {
        get throws { try XCTUnwrap(app.db as? any SQLDatabase) }
    }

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
        freshShape = try await Fixture.schemaSignature(on: sql)
        try await Fixture.run(Fixture.legacyShapeStatements, on: sql)

        try await app.homekitInventoryRepository.replace(with: inventory, syncedAt: Fixture.day(100))
        try await DirectorySync(store: app.deviceDirectory).sync(inventory, at: Fixture.day(100))
        try await seedHistories()
    }

    override func tearDown() async throws {
        if let app {
            // the tables are not in the shape `AddMeasuringPointName` made, so only the initial schema is reverted: it drops them
            try await sql.raw("DELETE FROM _fluent_migrations WHERE name = 'Server.AddMeasuringPointName'").run()
            try await app.autoRevert()
            try await app.asyncShutdown()
        }
    }

    // MARK: Data

    /// One entity with `count` changes, evenly spread from `first` to `last` (in days), the values counting up.
    @discardableResult
    private func seed(_ placeId: String,
                      _ name: String,
                      _ type: CharacteristicsType,
                      service: String? = nil,
                      first: Double = 1,
                      last: Double = 90,
                      count: Int = 400) async throws -> LegacyEntity {
        let entity = LegacyEntity(id: UUID(), placeId: placeId, name: name, service: service, type: type)
        try await sql.raw("""
            INSERT INTO entities (id, placeId, serviceName, characteristicType, characteristicsName)
            VALUES (\(bind: entity.id), \(bind: placeId), \(bind: name), \(bind: type.rawValue), \(bind: service))
            """).run()
        let shape = ValueDescriptor.descriptor(for: type).shape
        var changes: [EntityChangeDbItem] = []
        for index in 0 ..< count {
            let day = first + (last - first) * Double(index) / Double(max(count - 1, 1))
            let value: Value = type == .deadline ? .text("none") : .number(Double(index % 97) + 0.5)
            changes.append(EntityChangeDbItem(entityId: entity.id, timestamp: Fixture.day(day), value: value, shape: shape, origin: "homekit"))
        }
        for chunk in stride(from: 0, to: changes.count, by: 200).map({ Array(changes[$0 ..< min($0 + 200, changes.count)]) }) {
            try await chunk.create(on: app.db)
        }
        entities.append(entity)
        return entity
    }

    private func seedHistories() async throws {
        try await seed("Flur", "Eve Motion", .motionSensor, service: "Motion", first: 2, count: 1500)
        try await seed("Flur", "Eve Motion", .batterySensor, service: "Battery", first: 2, count: 60)
        try await seed("Bad", "Fenster Bad", .contactSensor, service: "Contact", first: 5, count: 800)
        // The sensor stood in the hallway until day 60; its entity still says so.
        try await seed("Flur", "Temperatur Sensor", .temperatureSensor, service: "Temperature", first: 10, last: 60, count: 3500)
        try await seed("Garten", "Rainbird", .valve, service: "Zone 3", first: 3, count: 800)
        try await seed("Wohnzimmer", "Alter Sensor", .temperatureSensor, service: "Temperature", count: 120)
        try await seed("server", "outdoor", .temperatureSensor, count: 500)
        try await seed("server", "electricityPrice", .energyPrice, count: 500)
        try await seed("server", "fireplace", .switcher, count: 30)
        try await seed("server", "fireplace", .deadline, count: 30)
        try await seed("server", "Bad", .targetTemperature, count: 200)
        try await seed("server", "Bad/Fenster Bad", .deadline, count: 100)
    }

    private var runner: HistoryMoveRunner {
        let app = try! XCTUnwrap(self.app) // swiftlint:disable:this force_try
        return HistoryMoveRunner(store: HistoryMoveStore(database: { app.db }), directory: app.deviceDirectory)
    }

    private let options = HistoryMoveOptions(fireplaceRoom: "Wohnzimmer")

    /// A fingerprint of the stored values: nothing of it may change in a move.
    private func fingerprint() async throws -> [String] {
        let sql = try self.sql
        let rows = try await sql.raw("""
            SELECT COUNT(*) AS n, COALESCE(SUM(\(ident: "number")), 0) AS s, MIN(\(ident: "timestamp")) AS a, MAX(\(ident: "timestamp")) AS b, COUNT(DISTINCT \(ident: "entityId")) AS e
            FROM \(ident: "entityChanges")
            """).all()
        let row = try XCTUnwrap(rows.first)
        let aggregates = try await sql.raw("SELECT COUNT(*) AS n FROM \(ident: "entityHourlyAggregates")").first()
        return try [
            "\(row.decode(column: "n", as: Int.self))", "\(row.decode(column: "s", as: Double.self))", "\(row.decode(column: "e", as: Int.self))",
            "\(aggregates?.decode(column: "n", as: Int.self) ?? -1)"
        ]
    }

    private func level(of entity: LegacyEntity) async throws -> (function: UUID?, room: UUID?, home: UUID?) {
        let stored = try await EntityDbItem.find(entity.id, on: app.db)
        return (stored?.functionId, stored?.roomId, stored?.homeId)
    }

    private func storedType(of entity: LegacyEntity) async throws -> String? {
        try await EntityDbItem.find(entity.id, on: app.db)?.characteristicType
    }

    private func entity(_ placeId: String, _ name: String, _ type: CharacteristicsType) throws -> LegacyEntity {
        try XCTUnwrap(entities.first { $0.placeId == placeId && $0.name == name && $0.type == type })
    }

    /// The move, with every match by name confirmed: the way `migrate-history --apply --confirmed` is run.
    @discardableResult
    private func moveEverything() async throws -> HistoryMoveRunner.Outcome {
        let dry = try await runner.run(apply: false, options: options)
        return try await runner.run(apply: true, confirmed: try HistoryMoveReport.confirmations(in: try dry.report.json()), options: options)
    }

    /// The schema step of the migration (`HistoryMoveFixture.schemaStep`), after its checks came back clean.
    private func applyTheSchemaStep() async throws {
        let sql = try self.sql
        let checks = HistoryMoveFixture.statements(in: HistoryMoveFixture.schemaStepChecks)
        let unmoved = try await sql.raw(SQLQueryString(checks[0])).first()?.decode(column: "n", as: Int.self)
        XCTAssertEqual(unmoved, 0, "rows without a level block the step")
        let duplicates = try await sql.raw(SQLQueryString(checks[1])).all()
        XCTAssertTrue(duplicates.isEmpty, "rows on the same level and type block the step")
        try await Fixture.run(HistoryMoveFixture.statements(in: HistoryMoveFixture.schemaStep), on: sql)
    }

    // MARK: Tests

    func testTheDryRunWritesNothingAndGivesTheLists() async throws {
        let before = try await fingerprint()
        let placementsBefore = try await app.deviceDirectory.snapshot().placements

        let outcome = try await runner.run(apply: false, options: options)

        XCTAssertEqual(outcome.moved, 0)
        for entity in entities {
            let untouched = try await level(of: entity)
            XCTAssertTrue(untouched.function == nil && untouched.room == nil && untouched.home == nil, "\(entity.placeId)/\(entity.name)")
        }
        let after = try await fingerprint()
        XCTAssertEqual(before, after)
        let placementsAfter = try await app.deviceDirectory.snapshot().placements
        XCTAssertEqual(placementsBefore, placementsAfter)
        XCTAssertEqual(outcome.report.nameOnly.map(\.entity.name), ["Temperatur Sensor"])
        XCTAssertEqual(outcome.report.nameOnly.first?.entity.changes, 3500)
        XCTAssertTrue(outcome.report.orphans.isEmpty)
        XCTAssertEqual(outcome.report.orphanedFunctions.flatMap(\.entities).map(\.name), ["Alter Sensor"])
        XCTAssertEqual(outcome.report.mixed.map(\.entity.name), ["Rainbird"])
    }

    func testTheRealRunMovesOnlyWhatIsConfirmedAndLeavesTheValuesAlone() async throws {
        let before = try await fingerprint()
        let dry = try await runner.run(apply: false, options: options)
        let confirmed = try HistoryMoveReport.confirmations(in: try dry.report.json())

        let outcome = try await runner.run(apply: true, confirmed: confirmed, options: options)

        // 12 entities: 10 direct or server-owned, the confirmed sensor and the one hung on a function without a device.
        XCTAssertEqual(outcome.moved, 12)
        let snapshot = try await app.deviceDirectory.snapshot()
        func function(_ name: String, of device: String) throws -> UUID {
            let deviceID = try XCTUnwrap(snapshot.devices.first { $0.name == device }).id
            return try XCTUnwrap(snapshot.functions.first { $0.deviceID == deviceID && $0.name == name }).id
        }
        let motion = try await level(of: entity("Flur", "Eve Motion", .motionSensor))
        XCTAssertEqual(motion.function, try function("Motion", of: "Eve Motion"))
        let sensor = try await level(of: entity("Flur", "Temperatur Sensor", .temperatureSensor))
        XCTAssertEqual(sensor.function, try function("Temperature", of: "Temperatur Sensor"))
        let rainbird = try await level(of: entity("Garten", "Rainbird", .valve))
        XCTAssertEqual(rainbird.function, try function("Zone 3", of: "Rainbird"))
        let orphan = try await level(of: entity("Wohnzimmer", "Alter Sensor", .temperatureSensor))
        let orphanFunction = try XCTUnwrap(orphan.function)
        XCTAssertNil(snapshot.functions.first { $0.id == orphanFunction }?.deviceID)
        XCTAssertNil(orphan.room)
        XCTAssertNil(orphan.home)
        let home = try XCTUnwrap(snapshot.homes.first).id
        let outdoor = try await level(of: entity("server", "outdoor", .temperatureSensor))
        XCTAssertEqual(outdoor.home, home)
        let price = try await level(of: entity("server", "electricityPrice", .energyPrice))
        XCTAssertEqual(price.home, home)
        let livingRoom = try XCTUnwrap(snapshot.rooms.first { $0.name == "Wohnzimmer" }).id
        let fire = try await level(of: entity("server", "fireplace", .switcher))
        XCTAssertEqual(fire.room, livingRoom)
        let question = try await level(of: entity("server", "fireplace", .deadline))
        XCTAssertEqual(question.room, livingRoom)
        let plan = try await level(of: entity("server", "Bad", .targetTemperature))
        XCTAssertEqual(plan.room, try XCTUnwrap(snapshot.rooms.first { $0.name == "Bad" }).id)
        let deadline = try await level(of: entity("server", "Bad/Fenster Bad", .deadline))
        XCTAssertEqual(deadline.function, try function("Contact", of: "Fenster Bad"))

        let after = try await fingerprint()
        XCTAssertEqual(before, after, "The values and the aggregates stay as they are")
    }

    /// The fireplace rows of the old schema were a switch and a deadline of the room "server"; the move gives them the
    /// types of a room. Every other row keeps its type.
    func testTheFireplaceRowsGetTheirNewTypes() async throws {
        try await moveEverything()

        let state = try await storedType(of: entity("server", "fireplace", .switcher))
        let question = try await storedType(of: entity("server", "fireplace", .deadline))
        XCTAssertEqual(state, CharacteristicsType.fireplaceState.rawValue)
        XCTAssertEqual(question, CharacteristicsType.fireplaceQuestion.rawValue)
        for other in entities where !(other.placeId == "server" && other.name == "fireplace") {
            let type = try await storedType(of: other)
            XCTAssertEqual(type, other.type.rawValue, "\(other.placeId)/\(other.name)")
        }
        // The window deadline of a contact is a deadline of its function and keeps its type.
        let windowDeadline = try await storedType(of: entity("server", "Bad/Fenster Bad", .deadline))
        XCTAssertEqual(windowDeadline, CharacteristicsType.deadline.rawValue)
    }

    func testWithoutAConfirmationTheNameOnlyMatchStaysUntouched() async throws {
        let outcome = try await runner.run(apply: true, options: options)

        XCTAssertEqual(outcome.moved, 11)
        let sensor = try await level(of: entity("Flur", "Temperatur Sensor", .temperatureSensor))
        XCTAssertNil(sensor.function)
    }

    func testARepeatedRunChangesNothing() async throws {
        let dry = try await runner.run(apply: false, options: options)
        let confirmed = try HistoryMoveReport.confirmations(in: try dry.report.json())
        try await runner.run(apply: true, confirmed: confirmed, options: options)
        let placements = try await app.deviceDeviceSnapshot()

        let again = try await runner.run(apply: true, confirmed: confirmed, options: options)

        XCTAssertEqual(again.moved, 0)
        XCTAssertEqual(again.report.summary.entities, 0, "Nothing is left to look at")
        let afterAgain = try await app.deviceDeviceSnapshot()
        XCTAssertEqual(placements, afterAgain)
    }

    func testPlacementsFollowTheFirstMeasurementAndTheOldRoom() async throws {
        try await moveEverything()

        let snapshot = try await app.deviceDirectory.snapshot()
        func placements(of device: String) throws -> [DirectoryPlacement] {
            let id = try XCTUnwrap(snapshot.devices.first { $0.name == device }).id
            return snapshot.placements.filter { $0.deviceID == id }.sorted { $0.from < $1.from }
        }
        func roomName(_ id: UUID) -> String? { snapshot.rooms.first { $0.id == id }?.name }

        let motion = try placements(of: "Eve Motion")
        XCTAssertEqual(motion.count, 1)
        XCTAssertEqual(motion[0].from, Fixture.day(2), "The first placement begins with the first measurement, not with the inventory")
        XCTAssertNil(motion[0].until)

        let sensor = try placements(of: "Temperatur Sensor")
        XCTAssertEqual(sensor.map { roomName($0.roomID) }, ["Flur", "Küche"])
        XCTAssertEqual(sensor[0].from, Fixture.day(10))
        XCTAssertEqual(sensor[0].until, Fixture.day(60))
        XCTAssertEqual(sensor[1].from, Fixture.day(60))
        XCTAssertNil(sensor[1].until)
    }

    func testTheBatteryHistoryIsOneSeriesAcrossARoomChange() async throws {
        let repository = app.entityStorageDbRepository
        try await moveEverything()
        try await applyTheSchemaStep()
        let snapshot = try await app.deviceDirectory.snapshot()
        let device = try XCTUnwrap(snapshot.devices.first { $0.name == "Eve Motion" })
        let battery = try XCTUnwrap(snapshot.functions.first { $0.deviceID == device.id && $0.name == "Battery" })
        let hallway = try XCTUnwrap(snapshot.rooms.first { $0.name == "Flur" }).id
        let bathroom = try XCTUnwrap(snapshot.rooms.first { $0.name == "Bad" }).id

        // The motion sensor is put into the bathroom: HomeKit shows it there from day 120, and it reports under its new room.
        var moved = inventory
        let hallwayIndex = try XCTUnwrap(moved.homes[0].rooms.firstIndex { $0.name == "Flur" })
        moved.homes[0].rooms[hallwayIndex].accessories = []
        let bathroomIndex = try XCTUnwrap(moved.homes[0].rooms.firstIndex { $0.name == "Bad" })
        moved.homes[0].rooms[bathroomIndex].accessories.append(Fixture.eveMotion())
        try await app.homekitInventoryRepository.replace(with: moved, syncedAt: Fixture.day(120))
        try await DirectorySync(store: app.deviceDirectory).sync(moved, at: Fixture.day(120))
        // The key of the battery is its function, whatever room the device reports from.
        let key = PropertyKey(function: FunctionID(battery.id), type: .batterySensor)
        for (day, value) in [(121.0, 88), (122.0, 87)] {
            try await repository.add(EntityStorageItem(key: key, timestamp: Fixture.day(day), stateOfCharge: value))
        }

        let series = try await repository.timestamps(ofFunction: battery.id, characteristicType: .batterySensor)
        XCTAssertEqual(series.count, 62, "60 old changes and the 2 after the move, in one series")
        XCTAssertEqual(series, series.sorted())
        let entityCount = try await EntityDbItem.query(on: app.db).filter(\.$functionId == battery.id)
            .filter(\.$characteristicType == CharacteristicsType.batterySensor.rawValue).count()
        XCTAssertEqual(entityCount, 1, "The new room follows the entity of the function; no second row starts")

        let oldRoom = try await repository.timestamps(inRoom: hallway, characteristicType: .batterySensor)
        let newRoom = try await repository.timestamps(inRoom: bathroom, characteristicType: .batterySensor)
        XCTAssertEqual(oldRoom.count, 60)
        XCTAssertTrue(oldRoom.allSatisfy { $0 < Fixture.day(120) }, "Nothing after the move in the old room")
        XCTAssertEqual(newRoom.count, 2)
        XCTAssertTrue(newRoom.allSatisfy { $0 >= Fixture.day(120) }, "Nothing before the move in the new room")
    }

    func testARenamedDeviceKeepsItsHistory() async throws {
        let repository = app.entityStorageDbRepository
        try await moveEverything()
        try await applyTheSchemaStep()
        let before = try entity("Flur", "Eve Motion", .batterySensor)
        let snapshot = try await app.deviceDirectory.snapshot()
        let device = try XCTUnwrap(snapshot.devices.first { $0.name == "Eve Motion" })
        let battery = try XCTUnwrap(snapshot.functions.first { $0.deviceID == device.id && $0.name == "Battery" })
        let key = PropertyKey(function: FunctionID(battery.id), type: .batterySensor)

        var renamed = inventory
        renamed.homes[0].rooms[0].accessories[0].name = "Melder Flur"
        try await app.homekitInventoryRepository.replace(with: renamed, syncedAt: Fixture.day(110))
        try await DirectorySync(store: app.deviceDirectory).sync(renamed, at: Fixture.day(110))
        let afterRename = try await app.deviceDirectory.snapshot()
        XCTAssertEqual(afterRename.devices.first { $0.id == device.id }?.name, "Melder Flur")
        XCTAssertEqual(afterRename.functions.first { $0.id == battery.id }?.deviceID, device.id, "The rename changes the name of the device, not the identity of its function")
        try await repository.add(EntityStorageItem(key: key, timestamp: Fixture.day(111), stateOfCharge: 70))

        let stored = try await EntityDbItem.query(on: app.db).filter(\.$characteristicType == CharacteristicsType.batterySensor.rawValue).all()
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(stored.first?.id, before.id)
        let history = try await repository.getHistory(for: key, startDate: nil, endDate: nil, cursor: nil, limit: 1000)
        XCTAssertEqual(history.count, 61)
    }

    func testTheHistoryEndpointsAnswerWithTheSameValuesAfterTheMove() async throws {
        let repository = app.entityStorageDbRepository
        // What each entity holds before the move, read by its id: the old key had no level to read it by.
        var before: [UUID: [Date]] = [:]
        for entity in entities {
            before[entity.id] = try await EntityChangeDbItem.query(on: app.db).filter(\.$entity.$id == entity.id)
                .sort(\.$timestamp, .descending).sort(\.$id, .descending).all().map(\.timestamp)
        }

        try await moveEverything()
        try await applyTheSchemaStep()

        var keys: [UUID: PropertyKey] = [:]
        for entity in entities { keys[entity.id] = try await EntityDbItem.find(entity.id, on: app.db)?.key }
        XCTAssertEqual(keys.count, entities.count)
        var compared = 0
        for entity in entities where entity.placeId != "server" {
            let key = try XCTUnwrap(keys[entity.id])
            let history = try await repository.getHistory(for: key, startDate: nil, endDate: nil, cursor: nil, limit: 100_000).map(\.timestamp)
            XCTAssertEqual(history, before[entity.id], "\(entity.placeId)/\(entity.name)")
            compared += history.count
        }
        XCTAssertGreaterThan(compared, 6000)
        // The current state of every history is the newest change of the same row, now found by its key.
        let current = try await repository.getAllCurrent()
        for entity in entities where entity.placeId != "server" {
            let key = try XCTUnwrap(keys[entity.id])
            XCTAssertEqual(current.first { $0.key == key }?.timestamp, before[entity.id]?.first, "\(entity.placeId)/\(entity.name)")
        }
        let motion = try entity("Flur", "Eve Motion", .motionSensor)
        let single = try await repository.getCurrent(try XCTUnwrap(keys[motion.id]))
        XCTAssertEqual(single?.timestamp, before[motion.id]?.first)
        let all = try await repository.getAllKeys()
        XCTAssertEqual(Set(all), Set(keys.values))
    }

    func testAnEntityCannotHangOnTwoLevels() async throws {
        let snapshot = try await app.deviceDirectory.snapshot()
        let motion = try entity("Flur", "Eve Motion", .motionSensor)
        let stored = try await EntityDbItem.find(motion.id, on: app.db)
        let item = try XCTUnwrap(stored)
        item.functionId = try XCTUnwrap(snapshot.functions.first).id
        item.homeId = try XCTUnwrap(snapshot.homes.first).id
        do {
            try await item.save(on: app.db)
            XCTFail("The CHECK constraint must refuse two levels")
        } catch {
            // expected
        }
    }

    func testTheCommandFailsWithAHintWhenTheColumnsAreMissing() async throws {
        let sql = try self.sql
        // The column drop needs the foreign keys and the check gone first; the names are those Fluent chose.
        let constraints = try await sql.raw("""
            SELECT CONSTRAINT_NAME AS n, CONSTRAINT_TYPE AS t FROM information_schema.TABLE_CONSTRAINTS
            WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'entities' AND CONSTRAINT_TYPE IN ('FOREIGN KEY', 'CHECK')
            """).all()
        for row in constraints {
            let name = try row.decode(column: "n", as: String.self)
            let type = try row.decode(column: "t", as: String.self)
            try await sql.raw(SQLQueryString("ALTER TABLE entities DROP \(unsafeRaw: type == "CHECK" ? "CHECK" : "FOREIGN KEY") \(ident: name)")).run()
        }
        try await sql.raw("ALTER TABLE entities DROP COLUMN functionId, DROP COLUMN roomId, DROP COLUMN homeId").run()

        do {
            _ = try await runner.run(apply: false, options: options)
            XCTFail("A database without the columns must be refused")
        } catch {
            XCTAssertTrue("\(error)".contains("migration plan"))
        }

        // The SQL of the migration plan (ticket 003, step 1), as written there, brings an old database to the schema the move runs on.
        try await sql.raw("""
            ALTER TABLE entities
              ADD COLUMN functionId BINARY(16) NULL, ADD COLUMN roomId BINARY(16) NULL, ADD COLUMN homeId BINARY(16) NULL,
              ADD CONSTRAINT fk_entities_functionId FOREIGN KEY (functionId) REFERENCES deviceFunctions (id) ON DELETE RESTRICT,
              ADD CONSTRAINT fk_entities_roomId FOREIGN KEY (roomId) REFERENCES rooms (id) ON DELETE RESTRICT,
              ADD CONSTRAINT fk_entities_homeId FOREIGN KEY (homeId) REFERENCES homes (id) ON DELETE RESTRICT,
              ADD CONSTRAINT chk_entities_one_level CHECK ((functionId IS NOT NULL) + (roomId IS NOT NULL) + (homeId IS NOT NULL) <= 1)
            """).run()
        let outcome = try await runner.run(apply: true, options: options)
        XCTAssertEqual(outcome.moved, 11)
    }

    // MARK: Conflicts

    /// A device that moved to another room left a second row of its battery under the old room: confirmed by name, both would
    /// land on one property. The row with the newest value takes it, the other one stays without a level and is listed
    /// ("zusammenführen"), nothing is merged or deleted.
    func testASecondRowOfOnePropertyStaysWithoutALevelAndIsListed() async throws {
        let left = try await seed("Garten", "Eve Motion", .batterySensor, service: "Battery", first: 2, last: 50, count: 40)

        let dry = try await runner.run(apply: false, options: options)
        XCTAssertEqual(dry.report.nameOnly.map(\.entity.placeId).sorted(), ["Flur", "Garten"], "Both rows are proposals until they are confirmed")
        let confirmed = try HistoryMoveReport.confirmations(in: try dry.report.json())
        let outcome = try await runner.run(apply: true, confirmed: confirmed, options: options)

        XCTAssertEqual(outcome.moved, 12, "The second row is not among the moved ones")
        XCTAssertEqual(outcome.report.orphans.map(\.entity.entityId), [left.id])
        XCTAssertTrue(try XCTUnwrap(outcome.report.orphans.first).reason.contains("zusammenführen"))
        let leftLevel = try await level(of: left)
        XCTAssertTrue(leftLevel.function == nil && leftLevel.room == nil && leftLevel.home == nil)
        let battery = try await level(of: entity("Flur", "Eve Motion", .batterySensor))
        XCTAssertNotNil(battery.function, "The row with the newest value keeps the function")
        // The row stays, and its values with it.
        let changes = try await EntityChangeDbItem.query(on: app.db).filter(\.$entity.$id == left.id).count()
        XCTAssertEqual(changes, 40)
    }

    // MARK: The schema step

    @discardableResult
    private func journal(_ kind: String, at day: Double, title: String, place: String?, name: String?, service: String?, type: CharacteristicsType?) async throws -> UUID {
        let id = UUID()
        try await sql.raw("""
            INSERT INTO journal (id, kind, timestamp, title, detail, entityPlaceId, entityName, entityCharacteristicsName, entityCharacteristicType)
            VALUES (\(bind: id), \(bind: kind), \(bind: Fixture.day(day)), \(bind: title), \(bind: "d"),
                    \(bind: place), \(bind: name), \(bind: service), \(bind: type?.rawValue))
            """).run()
        return id
    }

    /// The old database after the move and the schema step end in the same shape as a fresh database: columns, indexes,
    /// checks and foreign keys of `entities` and `journal`. The journal rows get the level and owner of their entity.
    func testTheSchemaStepBringsAMovedDatabaseToTheShapeOfAFreshOne() async throws {
        let legacyShape = try await Fixture.schemaSignature(on: sql)
        XCTAssertNotEqual(legacyShape, freshShape, "the helper reshaped the tables")
        let orphanCommand = try await journal("command", at: 50, title: "setTargetTemperature", place: "Wohnzimmer", name: "Alter Sensor", service: "Temperature", type: .temperatureSensor)
        let outdoorRun = try await journal("run", at: 51, title: "Outdoor", place: "server", name: "outdoor", service: nil, type: .temperatureSensor)
        let fireplaceRun = try await journal("run", at: 52, title: "Fireplace", place: "server", name: "fireplace", service: nil, type: .switcher)
        let fireplaceQuestionRun = try await journal("run", at: 53, title: "Fireplace question", place: "server", name: "fireplace", service: nil, type: .deadline)
        let contactRun = try await journal("run", at: 54, title: "Window", place: "Bad", name: "Fenster Bad", service: "Contact", type: .contactSensor)
        let push = try await journal("push", at: 55, title: "Push", place: nil, name: nil, service: nil, type: nil)
        let unknown = try await journal("command", at: 56, title: "Gone", place: "Nirgends", name: "Nichts", service: nil, type: .switcher)
        try await moveEverything()
        let before = try await fingerprint()

        try await applyTheSchemaStep()

        let after = try await Fixture.schemaSignature(on: sql)
        XCTAssertEqual(after, freshShape)
        let afterFingerprint = try await fingerprint()
        XCTAssertEqual(before, afterFingerprint, "The values stay as they are")
        let entityRows = try await EntityDbItem.query(on: app.db).count()
        XCTAssertEqual(entityRows, 12)

        func row(_ id: UUID) async throws -> (level: String?, owner: UUID?, type: String?) {
            let stored = try await JournalDbItem.find(id, on: app.db)
            let item = try XCTUnwrap(stored)
            return (item.entityLevel, item.entityOwnerId, item.entityCharacteristicType)
        }
        let snapshot = try await app.deviceDirectory.snapshot()
        let orphanedFunction = try await level(of: entity("Wohnzimmer", "Alter Sensor", .temperatureSensor)).function
        let command = try await row(orphanCommand)
        XCTAssertEqual(command.level, "function")
        XCTAssertEqual(command.owner, orphanedFunction)
        XCTAssertEqual(command.type, "temperatureSensor")
        let outdoor = try await row(outdoorRun)
        XCTAssertEqual(outdoor.level, "home")
        XCTAssertEqual(outdoor.owner, snapshot.homes.first?.id)
        let livingRoom = snapshot.rooms.first { $0.name == "Wohnzimmer" }?.id
        let fireplace = try await row(fireplaceRun)
        XCTAssertEqual(fireplace.level, "room")
        XCTAssertEqual(fireplace.owner, livingRoom)
        XCTAssertEqual(fireplace.type, "fireplaceState")
        let question = try await row(fireplaceQuestionRun)
        XCTAssertEqual(question.owner, livingRoom)
        XCTAssertEqual(question.type, "fireplaceQuestion")
        let contact = try await row(contactRun)
        XCTAssertEqual(contact.level, "function")
        XCTAssertNotNil(contact.owner)
        let pushRow = try await row(push)
        XCTAssertNil(pushRow.level)
        XCTAssertNil(pushRow.owner)
        let unknownRow = try await row(unknown)
        XCTAssertNil(unknownRow.level, "A row whose entity does not exist keeps no owner")
        XCTAssertNil(unknownRow.owner)
    }

    /// The checks in front of the step find what blocks it, and the refused step changes nothing of `entities`.
    func testTheChecksOfTheSchemaStepFindARowWithoutALevelAndTwoRowsOfOneProperty() async throws {
        let sql = try self.sql
        let checks = HistoryMoveFixture.statements(in: HistoryMoveFixture.schemaStepChecks)
        let entityStatements = Array(HistoryMoveFixture.statements(in: HistoryMoveFixture.schemaStep).suffix(1))
        let left = try await seed("Garten", "Eve Motion", .batterySensor, service: "Battery", first: 2, last: 50, count: 10)
        try await moveEverything()

        // One row has no level: the first check counts it, and the statement refuses.
        let unmoved = try await sql.raw(SQLQueryString(checks[0])).first()?.decode(column: "n", as: Int.self)
        XCTAssertEqual(unmoved, 1)
        do {
            try await Fixture.run(entityStatements, on: sql)
            XCTFail("The step must refuse a row without a level")
        } catch {
            // expected
        }
        var columns = try await entityColumns()
        XCTAssertTrue(columns.contains("placeId"), "A refused step leaves the name columns")

        // The row takes the level of the battery: the second check lists the two rows of one property.
        let battery = try await level(of: entity("Flur", "Eve Motion", .batterySensor))
        try await sql.raw("UPDATE entities SET functionId = \(bind: try XCTUnwrap(battery.function)) WHERE id = \(bind: left.id)").run()
        let noneLeft = try await sql.raw(SQLQueryString(checks[0])).first()?.decode(column: "n", as: Int.self)
        XCTAssertEqual(noneLeft, 0)
        let duplicates = try await sql.raw(SQLQueryString(checks[1])).all()
        XCTAssertEqual(duplicates.count, 1)
        XCTAssertEqual(try duplicates.first?.decode(column: "characteristicType", as: String.self), "batterySensor")
        XCTAssertEqual(try duplicates.first?.decode(column: "n", as: Int.self), 2)
        do {
            try await Fixture.run(entityStatements, on: sql)
            XCTFail("The step must refuse two rows of one property")
        } catch {
            // expected: the unique key
        }
        columns = try await entityColumns()
        XCTAssertTrue(columns.contains("placeId"))
        XCTAssertFalse(columns.contains("ownerId"))
    }

    private func entityColumns() async throws -> Set<String> {
        let rows = try await sql.raw("SELECT COLUMN_NAME AS v FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'entities'").all()
        return Set(try rows.map { try $0.decode(column: "v", as: String.self) })
    }
}

private extension Application {
    func deviceDeviceSnapshot() async throws -> [DirectoryPlacement] {
        try await deviceDirectory.snapshot().placements.sorted { $0.id.uuidString < $1.id.uuidString }
    }
}
