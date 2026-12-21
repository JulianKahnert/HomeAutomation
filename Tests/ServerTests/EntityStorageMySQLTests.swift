//
//  EntityStorageMySQLTests.swift
//  HomeAutomation
//
//  Runs only against a throwaway MySQL: set HA_TEST_MYSQL_PORT (host 127.0.0.1, database `t`, user `u`, password `p`), e.g.
//  docker run --rm -p 33307:3306 -e MYSQL_ROOT_PASSWORD=x -e MYSQL_DATABASE=t -e MYSQL_USER=u -e MYSQL_PASSWORD=p mysql:9
//  Never point it at a real database: it creates and fills the tables.

import Fluent
import FluentMySQLDriver
import HAApplicationLayer
@testable import HAModels
@testable import ServerKit
import SQLKit
import StarActorSystem
import XCTVapor

final class EntityStorageMySQLTests: XCTestCase {
    private var app: Application!
    /// The properties of these tests hang on functions without a device (the foreign key wants a row), by name.
    private var functions: [String: FunctionID] = [:]
    private var rooms: [String: RoomID] = [:]
    private var homeID: HomeID?
    private var co2: PropertyKey!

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
        functions = [:]
        rooms = [:]
        homeID = nil
        co2 = try await key("Air", .carbonDioxideSensorId)
    }

    override func tearDown() async throws {
        if let app {
            try await app.autoRevert()
            try await app.asyncShutdown()
        }
    }

    // MARK: - directory

    /// The function behind the properties of a test: a function without a device, created on first use.
    private func function(_ name: String) async throws -> FunctionID {
        if let known = functions[name] { return known }
        let function = DirectoryFunction(id: UUID(), deviceID: nil, kind: .other, name: name, lastSeen: Date(timeIntervalSince1970: 0))
        try await DeviceFunctionDbItem(function).create(on: app.db)
        functions[name] = FunctionID(function.id)
        return FunctionID(function.id)
    }

    private func home() async throws -> HomeID {
        if let homeID { return homeID }
        let home = DirectoryHome(id: UUID(), name: "Zuhause")
        try await HomeDbItem(home).create(on: app.db)
        homeID = HomeID(home.id)
        return HomeID(home.id)
    }

    private func room(_ name: String) async throws -> RoomID {
        if let known = rooms[name] { return known }
        let room = DirectoryRoom(id: UUID(), homeID: try await home().raw, name: name)
        try await RoomDbItem(room).create(on: app.db)
        rooms[name] = RoomID(room.id)
        return RoomID(room.id)
    }

    /// The key of the property `type` of the function `name`.
    private func key(_ name: String, _ type: CharacteristicsType) async throws -> PropertyKey {
        PropertyKey(function: try await function(name), type: type)
    }

    /// `POST /history/query` answers from the database for history older than the 3 hours the HomeManager keeps in memory.
    func testHistoryRouteReadsTheWholeHistoryFromTheDatabase() async throws {
        app.environment.arguments = ["serve"]
        app.authToken = "history-test-token"
        app.authDisabled = false
        app.homeAutomationConfigService = HomeAutomationConfigService(persist: { _ in })
        app.automationService = try await makeAutomationService(automations: [])
        app.starActorSystem = StarActorSystem(name: "history-tests")
        let repository = app.entityStorageDbRepository
        let homeManager = await HomeManager(getAdapter: { nil },
                                            storageRepo: repository,
                                            notificationSender: SilentSender(),
                                            location: Location(latitude: 52.52, longitude: 13.405))
        app.homeManager = homeManager
        try routes(app)
        let id = try await key("Sensor", .temperatureSensor)
        let now = Date()
        for (hoursAgo, value) in [(30.0, 17.0), (10.0, 18.0), (0.5, 19.0)] {
            let item = EntityStorageItem(key: id,
                                         timestamp: now.addingTimeInterval(-hoursAgo * 3600),
                                         temperatureInC: Measurement(value: value, unit: .celsius))
            try await repository.add(item)
        }
        await homeManager.loadCurrentStates(timeout: .seconds(5))

        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let json: [String: Any] = ["keys": [["level": id.owner.level.rawValue, "id": id.owner.rawID.uuidString, "characteristicType": CharacteristicsType.temperatureSensor.rawValue]],
                                   "start": now.addingTimeInterval(-40 * 3600).formatted(format)]
        try await app.test(.POST,
                           "/history/query",
                           beforeRequest: { req in
            req.headers.add(name: .authorization, value: "Bearer history-test-token")
            req.headers.contentType = .json
            req.body = ByteBuffer(data: try JSONSerialization.data(withJSONObject: json))
        }, afterResponse: { res async throws in
            XCTAssertEqual(res.status, .ok)
            let answer = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(res.body.readableBytesView)) as? [String: Any])
            let result = try XCTUnwrap((answer["results"] as? [[String: Any]])?.first)
            XCTAssertEqual((result["entries"] as? [[String: Any]])?.count, 3)
        })
    }

    func testHeatingFieldsRoundTrip() async throws {
        let repository = app.entityStorageDbRepository
        let mode = try await key("Thermostat", .heatingMode)
        let valve = try await key("Thermostat", .valvePosition)
        let calibration = try await key("Thermostat", .temperatureCalibration)
        for (offset, values) in [(0, (HeatingMode.off, 0, -2.5)), (1, (.auto, 100, 0.3))] {
            let timestamp = Date(timeIntervalSince1970: Double(1_000 + offset))
            try await repository.add(EntityStorageItem(key: mode, timestamp: timestamp, heatingMode: values.0))
            try await repository.add(EntityStorageItem(key: valve, timestamp: timestamp, valvePositionPercent: values.1))
            try await repository.add(EntityStorageItem(key: calibration, timestamp: timestamp, temperatureCalibrationInC: values.2))
        }

        let modes = try await repository.getHistory(for: mode, startDate: nil, endDate: nil, cursor: nil, limit: 10)
        let valves = try await repository.getHistory(for: valve, startDate: nil, endDate: nil, cursor: nil, limit: 10)
        let calibrations = try await repository.getHistory(for: calibration, startDate: nil, endDate: nil, cursor: nil, limit: 10)

        XCTAssertEqual(modes.map(\.heatingMode), [.auto, .off])
        XCTAssertEqual(valves.map(\.valvePositionPercent), [100, 0])
        XCTAssertEqual(calibrations.map(\.temperatureCalibrationInC), [0.3, -2.5])
    }

    func testUnknownHeatingModeIsReadAsNil() async throws {
        let id = try await key("Thermo", .heatingMode)
        try await insertChange(id, at: 1_000, .number(9))

        let item = try await app.entityStorageDbRepository.getCurrent(id)

        XCTAssertNotNil(item)
        XCTAssertNil(item?.heatingMode)
    }

    func testEveryValueKindIsStoredAndReadBackUnchanged() async throws {
        let repository = app.entityStorageDbRepository
        for (index, sample) in EntityStorageMappingTests.samples.enumerated() {
            let id = try await key("Device\(index)", sample.0)
            let item = try XCTUnwrap(EntityStorageItem(key: id, timestamp: Date(timeIntervalSince1970: 1_000), value: sample.1, origin: .job("valves")))
            try await repository.add(item)

            let restored = try await repository.getCurrent(id)

            // the current state also carries the time of its last report, which is the change's own time here
            var expected = item
            expected.lastReport = item.timestamp
            XCTAssertEqual(restored, expected, "\(sample.0)")
        }
    }

    // MARK: - measuring points

    /// The old key below allows one property per level and type, so no named property may stay in the table.
    private func removeNamedProperties() throws {
        let app = try XCTUnwrap(app)
        addTeardownBlock {
            let named = try await EntityDbItem.query(on: app.db).filter(\.$name != nil).all().map { try $0.requireID() }
            try await EntityChangeDbItem.query(on: app.db).filter(\.$entity.$id ~~ named).delete()
            try await EntityDbItem.query(on: app.db).filter(\.$name != nil).delete()
        }
    }

    /// The statements of `scripts/migrations/add-measuring-point-name.sql`.
    private func measuringPointScript() throws -> [String] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: root.appendingPathComponent("scripts/migrations/add-measuring-point-name.sql"), encoding: .utf8)
        return HistoryMoveFixture.statements(in: script)
    }

    func testMeasuringPointsOfOneRoomAreSeparatePropertiesAndOldRowsStayReadable() async throws {
        try removeNamedProperties()
        let repository = app.entityStorageDbRepository
        let room = try await room("Keller")
        let unnamed = PropertyKey(room: room, type: .genericTemperature)
        let flow = PropertyKey(room: room, type: .genericTemperature, name: "Vorlauf")
        let back = PropertyKey(room: room, type: .genericTemperature, name: "Rücklauf")
        for (key, value) in [(unnamed, 10.0), (flow, 41.5), (back, 33.0), (flow, 42.0)] {
            try await repository.add(XCTUnwrap(EntityStorageItem(key: key, timestamp: Date(timeIntervalSince1970: 1_000 + value), value: .number(value), origin: .server)))
        }

        let flowHistory = try await repository.getHistory(forAny: [flow], startDate: nil, limit: 10)
        let backCurrent = try await repository.getCurrent(back)
        let unnamedCurrent = try await repository.getCurrent(unnamed)
        let keys = try await repository.getAllKeys()
        let page = try await repository.historyPage(of: flow, start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 2_000), after: nil, limit: 10, sampleSeconds: nil, includePrevious: false)
        let missing = try await repository.historyPage(of: PropertyKey(room: room, type: .genericTemperature, name: "Nope"), start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 2_000), after: nil, limit: 10, sampleSeconds: nil, includePrevious: false)

        XCTAssertEqual(flowHistory.compactMap { $0.value }, [.number(42), .number(41.5)])
        XCTAssertEqual(flowHistory.map(\.key), [flow, flow])
        XCTAssertEqual(backCurrent?.value, .number(33))
        XCTAssertEqual(unnamedCurrent?.value, .number(10))
        XCTAssertEqual(Set(keys.filter { $0.type == .genericTemperature }), [unnamed, flow, back])
        XCTAssertEqual(page?.changes.count, 2)
        XCTAssertNil(missing)
        let rows = try await EntityDbItem.query(on: app.db).filter(\.$characteristicType == "genericTemperature").count()
        XCTAssertEqual(rows, 3)
    }

    /// Spec 003 seam: `HomeManager.report` to the database. Two names in one room stay two properties with their own history.
    func testReportsOfTwoMeasuringPointsOfOneRoomReachTheDatabaseSeparately() async throws {
        try removeNamedProperties()
        let repository = app.entityStorageDbRepository
        let room = try await room("Keller")
        let flow = PropertyKey(room: room, type: .genericTemperature, name: "Vorlauf")
        let back = PropertyKey(room: room, type: .genericTemperature, name: "Rücklauf")
        let homeManager = await HomeManager(getAdapter: { nil },
                                            storageRepo: repository,
                                            notificationSender: SilentSender(),
                                            location: Location(latitude: 52.52, longitude: 13.405))

        _ = try await homeManager.report(flow, value: .number(41.5))
        _ = try await homeManager.report(back, value: .number(33))

        // the write to the database follows the report asynchronously
        var flowHistory: [EntityStorageItem] = []
        var backHistory: [EntityStorageItem] = []
        for _ in 0 ..< 50 where flowHistory.isEmpty || backHistory.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
            flowHistory = try await repository.getHistory(forAny: [flow], startDate: nil, limit: 10)
            backHistory = try await repository.getHistory(forAny: [back], startDate: nil, limit: 10)
        }
        XCTAssertEqual(flowHistory.compactMap(\.value), [.number(41.5)])
        XCTAssertEqual(backHistory.compactMap(\.value), [.number(33)])
        let rows = try await EntityDbItem.query(on: app.db).filter(\.$characteristicType == "genericTemperature").count()
        XCTAssertEqual(rows, 2)
    }

    func testTheMigrationKeepsExistingRowsWithoutAName() async throws {
        try removeNamedProperties()
        let repository = app.entityStorageDbRepository
        let room = try await room("Keller")
        let unnamed = PropertyKey(room: room, type: .genericTemperature)
        // the shape before the column existed
        let sql = try XCTUnwrap(app.db as? SQLDatabase)
        try await sql.raw("ALTER TABLE entities DROP INDEX uq_entities_owner_type_name, DROP COLUMN nameKey, DROP COLUMN name, ADD CONSTRAINT uq_entities_owner_type UNIQUE (ownerId, characteristicType)").run()
        // a row of the old schema
        let entityId = UUID()
        try await sql.raw("INSERT INTO \(ident: EntityDbItem.schema) (\(ident: "id"), \(ident: "characteristicType"), \(ident: "roomId")) VALUES (\(bind: entityId), 'genericTemperature', \(bind: room.raw))").run()
        try await sql.raw("INSERT INTO \(ident: EntityChangeDbItem.schema) (\(ident: "entityId"), \(ident: "timestamp"), \(ident: "number"), \(ident: "origin")) VALUES (\(bind: entityId), \(bind: Date(timeIntervalSince1970: 1_000)), 10, 'server')").run()

        try await HistoryMoveFixture.run(measuringPointScript(), on: sql)

        let flow = PropertyKey(room: room, type: .genericTemperature, name: "Vorlauf")
        try await repository.add(XCTUnwrap(EntityStorageItem(key: flow, timestamp: Date(timeIntervalSince1970: 1_001), value: .number(41), origin: .server)))
        let old = try await repository.getCurrent(unnamed)
        XCTAssertEqual(old?.value, .number(10))
        XCTAssertNil(old?.key.name)
        let named = try await repository.getCurrent(flow)
        XCTAssertEqual(named?.value, .number(41))
        // the unique key still holds one property per level, type and name
        let duplicate = EntityDbItem(key: flow)
        await assertThrowsAsync("A second row of the same measuring point was accepted") {
            try await duplicate.save(on: app.db)
        }
        let duplicateUnnamed = EntityDbItem(key: unnamed)
        await assertThrowsAsync("A second row without a name was accepted") {
            try await duplicateUnnamed.save(on: app.db)
        }
    }

    private func assertThrowsAsync(_ message: String, _ body: () async throws -> Void) async {
        var failure: Error?
        do {
            try await body()
        } catch {
            failure = error
        }
        XCTAssertNotNil(failure, message)
    }

    func testOldTableIsGone() async throws {
        let repository = app.entityStorageDbRepository
        let id = try await key("Lamp", .switcher)
        try await repository.add(EntityStorageItem(key: id, timestamp: Date(timeIntervalSince1970: 1_000), isDeviceOn: true))

        let sql = try XCTUnwrap(app.db as? SQLDatabase)
        let old = try await sql.raw("SELECT TABLE_NAME FROM information_schema.tables WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'entityItems'").all().count
        let entities = try await EntityDbItem.query(on: app.db).count()
        let changes = try await EntityChangeDbItem.query(on: app.db).count()

        // the first write of a property creates its row: `co2` has none yet
        XCTAssertEqual([old, entities, changes], [0, 1, 1])
    }

    func testGetAllKeysReturnsEachPropertyOnce() async throws {
        let repository = app.entityStorageDbRepository
        let temperature = try await key("Thermostat", .temperatureSensor)
        let valve = try await key("Thermostat", .valvePosition)
        let lamp = try await key("Lamp", .switcher)
        let items = [
            EntityStorageItem(key: temperature, timestamp: Date(timeIntervalSince1970: 0), temperatureInC: Measurement(value: 20, unit: .celsius)),
            EntityStorageItem(key: temperature, timestamp: Date(timeIntervalSince1970: 1), temperatureInC: Measurement(value: 22, unit: .celsius)),
            EntityStorageItem(key: valve, timestamp: Date(timeIntervalSince1970: 2), valvePositionPercent: 40),
            EntityStorageItem(key: lamp, timestamp: Date(timeIntervalSince1970: 3), isDeviceOn: true)
        ]
        for item in items {
            try await repository.add(item)
        }

        let keys = try await repository.getAllKeys()

        XCTAssertEqual(keys.count, 3)
        XCTAssertEqual(Set(keys), Set([temperature, valve, lamp]))
    }

    func testGetAllCurrentReturnsTheNewestStateOfEveryEntity() async throws {
        let repository = app.entityStorageDbRepository
        let contact = try await key("Window", .contactSensor)
        let lamp = try await key("Lamp", .switcher)
        try await repository.add(EntityStorageItem(key: contact, timestamp: Date(timeIntervalSince1970: 1_000), isContactOpen: false))
        try await repository.add(EntityStorageItem(key: contact, timestamp: Date(timeIntervalSince1970: 3_000), isContactOpen: true))
        try await repository.add(EntityStorageItem(key: lamp, timestamp: Date(timeIntervalSince1970: 2_000), isDeviceOn: true))
        try await repository.add(EntityStorageItem(key: lamp, timestamp: Date(timeIntervalSince1970: 1_500), isDeviceOn: false))
        // A directory entry without any change is no state; one of an unknown type is skipped.
        try await EntityDbItem(key: try await key("Empty", .switcher)).save(on: app.db)
        let gone = EntityDbItem(key: try await key("Gone", .switcher))
        gone.characteristicType = "noLongerKnown"
        try await gone.save(on: app.db)
        try await EntityChangeDbItem(entityId: gone.requireID(), timestamp: Date(timeIntervalSince1970: 4_000), value: .bool(true), origin: "homekit").save(on: app.db)

        let items = try await repository.getAllCurrent().sorted { $0.timestamp < $1.timestamp }

        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.map(\.key), [lamp, contact])
        XCTAssertEqual(items.map(\.timestamp), [Date(timeIntervalSince1970: 2_000), Date(timeIntervalSince1970: 3_000)])
        XCTAssertEqual(items.first?.isDeviceOn, true)
        XCTAssertEqual(items.last?.isContactOpen, true)
    }

    func testGetAllCurrentPicksTheRowOfGetCurrentForEqualTimestamps() async throws {
        let repository = app.entityStorageDbRepository
        let lamp = try await key("Lamp", .switcher)
        // Equal timestamps: the row written last (the higher id) is the current one.
        for isDeviceOn in [false, true] {
            try await insertChange(lamp, at: 1_000, .bool(isDeviceOn))
        }

        let all = try await repository.getAllCurrent()
        let current = try await repository.getCurrent(lamp)

        XCTAssertEqual(all.map(\.isDeviceOn), [true])
        XCTAssertEqual(current?.isDeviceOn, true)
    }

    // MARK: - storage rules

    private let hour = Date(timeIntervalSince1970: 1_699_999_200)

    private func insertRaw(_ id: PropertyKey, minutes: Double, co2: Int? = nil, lux: Double? = nil, isOn: Bool? = nil) async throws {
        let value: Value = co2.map { .number(Double($0)) } ?? lux.map { .number($0) } ?? .bool(isOn ?? false)
        try await insertChange(id, at: hour.timeIntervalSince1970 + minutes * 60, value)
    }

    /// The entity row of a property, `nil` while no value was written.
    private func entityRow(of key: PropertyKey) async throws -> EntityDbItem? {
        let query = EntityDbItem.query(on: app.db).filter(\.$characteristicType == key.type.rawValue)
        let ownerQuery = switch key.owner {
        case .function(let owner): query.filter(\.$functionId == owner.raw)
        case .room(let owner): query.filter(\.$roomId == owner.raw)
        case .home(let owner): query.filter(\.$homeId == owner.raw)
        }
        return try await ownerQuery.first()
    }

    /// Writes a change row directly, past the repository's dead band.
    private func insertChange(_ id: PropertyKey, at seconds: Double, _ value: Value) async throws {
        let entity: EntityDbItem
        if let existing = try await entityRow(of: id) {
            entity = existing
        } else {
            entity = EntityDbItem(key: id)
            try await entity.save(on: app.db)
        }
        let change = try EntityChangeDbItem(entityId: entity.requireID(), timestamp: Date(timeIntervalSince1970: seconds), value: value, shape: ValueDescriptor.descriptor(for: id.type).shape, origin: "homekit")
        try await change.save(on: app.db)
    }

    func testCO2WriteSkipsValuesInsideTheDeadBand() async throws {
        let repository = app.entityStorageDbRepository
        for (minutes, ppm) in [(0.0, 800), (1, 810), (2, 776), (3, 830), (4, 0), (5, 10), (20, 10)] {
            try await repository.add(EntityStorageItem(key: co2, timestamp: hour.addingTimeInterval(minutes * 60), carbonDioxideSensorId: ppm))
        }

        let items = try await repository.getHistory(for: co2, startDate: nil, endDate: nil, cursor: nil, limit: 10)

        // 810 and 776 are within 25 ppm of 800; 10 within 25 of 0; the last 10 comes after 15 minutes.
        XCTAssertEqual(items.map(\.carbonDioxideSensorId), [10, 0, 830, 800])
    }

    /// A change stores the time of its report with it; a report that changed nothing writes only that time, and an
    /// older time never replaces a newer one. Only the current state carries it, the history does not.
    func testLastReportIsStoredWithAChangeAndByAnUnchangedReport() async throws {
        let repository = app.entityStorageDbRepository
        let lamp = try await key("Lamp", .switcher)
        let reported = hour.addingTimeInterval(120)
        try await repository.add(EntityStorageItem(key: lamp, timestamp: hour, isDeviceOn: true))
        var current = try await repository.getCurrent(lamp)
        XCTAssertEqual(current?.lastReport, hour, "a stored change shows as a report through its own timestamp")
        // the HomeManager writes the time of a change's report through the same throttled call as an unchanged report
        try await repository.recordLastReport(of: lamp, at: reported)
        current = try await repository.getCurrent(lamp)
        XCTAssertEqual(current?.lastReport, reported)

        try await repository.recordLastReport(of: lamp, at: reported.addingTimeInterval(400))
        try await repository.recordLastReport(of: lamp, at: reported.addingTimeInterval(100))
        current = try await repository.getCurrent(lamp)
        XCTAssertEqual(current?.lastReport, reported.addingTimeInterval(400))
        let all = try await repository.getAllCurrent()
        XCTAssertEqual(all.first { $0.key == lamp }?.lastReport, reported.addingTimeInterval(400))

        let history = try await repository.getHistory(for: lamp, startDate: nil, endDate: nil, cursor: nil, limit: 10)
        XCTAssertEqual(history.map(\.lastReport), [nil])
    }

    func testRollupAggregatesPerHourWithoutZeroPPMAndDeletesRawRows() async throws {
        let repository = app.entityStorageDbRepository
        let lamp = try await key("Lamp", .switcher)
        let lux = try await key("Lux", .lightSensor)
        for (minutes, ppm) in [(5.0, 0), (10, 400), (20, 600), (50, 500), (70, 700), (125, 900)] {
            try await insertRaw(co2, minutes: minutes, co2: ppm)
        }
        try await insertRaw(lamp, minutes: 10, isOn: true)
        try await insertRaw(lux, minutes: 10, lux: 0)

        try await repository.rollUpHourly(type: .carbonDioxideSensorId,
                                          validRange: ValueDescriptor.descriptor(for: .carbonDioxideSensorId).storage.validRange,
                                          olderThan: hour.addingTimeInterval(2 * 3600))

        let aggregates = try await repository.hourlyAggregates(of: co2)
        XCTAssertEqual(aggregates, [
            EntityHourlyAggregate(key: co2, hourStart: hour, minValue: 400, meanValue: 500, maxValue: 600, lastValue: 500, valueCount: 3),
            EntityHourlyAggregate(key: co2, hourStart: hour.addingTimeInterval(3600), minValue: 700, meanValue: 700, maxValue: 700, lastValue: 700, valueCount: 1)
        ])
        let remaining = try await repository.getHistory(for: co2, startDate: nil, endDate: nil, cursor: nil, limit: 10)
        XCTAssertEqual(remaining.map(\.carbonDioxideSensorId), [900])
        let lampRows = try await repository.getHistory(for: lamp, startDate: nil, endDate: nil, cursor: nil, limit: 10)
        XCTAssertEqual(lampRows.count, 1)
        let luxRows = try await repository.getHistory(for: lux, startDate: nil, endDate: nil, cursor: nil, limit: 10)
        XCTAssertEqual(luxRows.count, 1)
    }

    func testRollupMergesALateRowIntoAnExistingHour() async throws {
        let repository = app.entityStorageDbRepository
        let cutoff = hour.addingTimeInterval(3600)
        try await insertRaw(co2, minutes: 10, co2: 400)
        try await repository.rollUpHourly(type: .carbonDioxideSensorId, validRange: 1...100_000, olderThan: cutoff)
        try await insertRaw(co2, minutes: 30, co2: 800)
        try await repository.rollUpHourly(type: .carbonDioxideSensorId, validRange: 1...100_000, olderThan: cutoff)

        let aggregates = try await repository.hourlyAggregates(of: co2)
        XCTAssertEqual(aggregates, [EntityHourlyAggregate(key: co2, hourStart: hour, minValue: 400, meanValue: 600, maxValue: 800, lastValue: 800, valueCount: 2)])
    }

    func testDeleteEntriesOfTypeKeepsOtherTypes() async throws {
        let repository = app.entityStorageDbRepository
        let lamp = try await key("Lamp", .switcher)
        try await insertRaw(co2, minutes: 0, co2: 500)
        try await insertRaw(co2, minutes: 90, co2: 600)
        try await insertRaw(lamp, minutes: 0, isOn: true)

        try await repository.deleteEntries(ofType: .carbonDioxideSensorId, olderThan: hour.addingTimeInterval(3600))

        let co2Rows = try await repository.getHistory(for: co2, startDate: nil, endDate: nil, cursor: nil, limit: 10)
        XCTAssertEqual(co2Rows.map(\.carbonDioxideSensorId), [600])
        let lampRows = try await repository.getHistory(for: lamp, startDate: nil, endDate: nil, cursor: nil, limit: 10)
        XCTAssertEqual(lampRows.count, 1)
    }

    func testEntitiesWithRowCountFindsOnlyNoisyEntitiesInTheWindow() async throws {
        let repository = app.entityStorageDbRepository
        let lamp = try await key("Lamp", .switcher)
        for minute in 0..<6 {
            try await insertRaw(co2, minutes: Double(minute), co2: 500 + minute)
        }
        try await insertRaw(co2, minutes: -10, co2: 400)
        try await insertRaw(lamp, minutes: 1, isOn: true)

        let noisy = try await repository.entitiesWithRowCount(above: 5, since: hour)

        XCTAssertEqual(noisy, [EntityRowCount(level: "function", ownerId: co2.owner.rawID, characteristicType: "carbonDioxideSensorId", rows: 6)])
    }

    func testChangeIndexServesTheEntityLookup() async throws {
        let sql = try XCTUnwrap(app.db as? SQLDatabase)
        let rows = try await sql.raw("SELECT COLUMN_NAME FROM information_schema.statistics WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'entityChanges' AND INDEX_NAME = 'idx_entityChanges_entity_timestamp' ORDER BY SEQ_IN_INDEX").all()
        XCTAssertEqual(try rows.map { try $0.decode(column: "COLUMN_NAME", as: String.self) }, ["entityId", "timestamp"])
    }

    // MARK: - tuning (M1-M18 of the MySQL review)

    /// `getHistory` orders equal timestamps by id, newest write first.
    func testHistoryOrdersEqualTimestampsByTheRowWrittenLast() async throws {
        let repository = app.entityStorageDbRepository
        let lamp = try await key("Lamp", .switcher)
        for isDeviceOn in [true, false, true] {
            try await insertChange(lamp, at: 1_000, .bool(isDeviceOn))
        }
        try await insertChange(lamp, at: 2_000, .bool(false))

        let history = try await repository.getHistory(for: lamp, startDate: nil, endDate: nil, cursor: nil, limit: 10)

        XCTAssertEqual(history.map(\.isDeviceOn), [false, true, false, true])
    }

    /// The rollup works one entity and one day at a time: rows over several days and two entities all end up rolled up.
    func testRollupAcrossSeveralDaysAndEntitiesKeepsTheNewerRows() async throws {
        let repository = app.entityStorageDbRepository
        let second = try await key("Bad Air", .carbonDioxideSensorId)
        for day in 0..<3 {
            for id in [co2.unwrapped, second] {
                try await insertRaw(id, minutes: Double(day * 1_440 + 10), co2: 400 + day)
                try await insertRaw(id, minutes: Double(day * 1_440 + 20), co2: 500 + day)
            }
        }
        let cutoff = hour.addingTimeInterval(2 * 86_400)  // keeps the third day's rows

        try await repository.rollUpHourly(type: .carbonDioxideSensorId, validRange: 1...100_000, olderThan: cutoff)

        for id in [co2.unwrapped, second] {
            let aggregates = try await repository.hourlyAggregates(of: id)
            XCTAssertEqual(aggregates.map(\.hourStart), [hour, hour.addingTimeInterval(86_400)])
            XCTAssertEqual(aggregates.map(\.valueCount), [2, 2])
            XCTAssertEqual(aggregates.map(\.lastValue), [500, 501])
            let remaining = try await repository.getHistory(for: id, startDate: nil, endDate: nil, cursor: nil, limit: 10)
            XCTAssertEqual(remaining.map(\.carbonDioxideSensorId), [502, 402])
        }
    }

    /// More rows than one delete batch: every old row of the type goes, a newer one and other types stay.
    func testDeleteEntriesOfTypeDeletesMoreThanOneBatch() async throws {
        let repository = app.entityStorageDbRepository
        let lamp = try await key("Lamp", .switcher)
        try await insertRaw(lamp, minutes: 0, isOn: true)
        try await insertRaw(co2, minutes: 0, co2: 500)  // creates the directory entry
        let co2Row = try await entityRow(of: co2)
        let entityKey = try XCTUnwrap(co2Row).requireID()
        let rows = (0...EntityStorageDbRepository.deleteBatchSize).map { index in
            EntityChangeDbItem(entityId: entityKey, timestamp: hour.addingTimeInterval(-Double(index + 1)), value: .number(500), origin: "homekit")
        }
        for chunk in stride(from: 0, to: rows.count, by: 2_000) {
            try await rows[chunk..<min(chunk + 2_000, rows.count)].create(on: app.db)
        }
        try await insertRaw(co2, minutes: 90, co2: 600)

        try await repository.deleteEntries(ofType: .carbonDioxideSensorId, olderThan: hour.addingTimeInterval(3_600))

        let co2Rows = try await repository.getHistory(for: co2, startDate: nil, endDate: nil, cursor: nil, limit: 10)
        XCTAssertEqual(co2Rows.map(\.carbonDioxideSensorId), [600])
        let lampRows = try await repository.getHistory(for: lamp, startDate: nil, endDate: nil, cursor: nil, limit: 10)
        XCTAssertEqual(lampRows.count, 1)
    }

    /// The names of the directory (rooms here) that differ only in case or accent are different rows (binary collation),
    /// and so are the properties that hang on them.
    func testRoomsDifferingInCaseOrAccentAreDifferentProperties() async throws {
        let repository = app.entityStorageDbRepository
        let names = ["Bad", "bad", "Küche", "Kuche"]
        var keys: [PropertyKey] = []
        for (index, name) in names.enumerated() {
            let id = PropertyKey(room: try await room(name), type: .targetTemperature)
            keys.append(id)
            try await repository.add(EntityStorageItem(key: id, timestamp: Date(timeIntervalSince1970: Double(index)), targetTemperatureInC: 20 + Double(index)))
        }

        let stored = try await repository.getAllKeys()
        XCTAssertEqual(Set(stored), Set(keys))
        for (index, id) in keys.enumerated() {
            let history = try await repository.getHistory(for: id, startDate: nil, endDate: nil, cursor: nil, limit: 10)
            XCTAssertEqual(history.map(\.targetTemperatureInC), [20 + Double(index)], names[index])
        }
    }

    /// The history of several properties is one read: the newest rows across all of them, the limit counted once, and a
    /// property that was not asked for stays out.
    func testHistoryOfSeveralKeysIsOneReadWithOneLimit() async throws {
        let repository = app.entityStorageDbRepository
        let first = try await key("First", .temperatureSensor)
        let second = try await key("Second", .temperatureSensor)
        let third = try await key("Third", .temperatureSensor)
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        for (index, id) in [first, second, third, first, second, third].enumerated() {
            try await repository.add(EntityStorageItem(key: id, timestamp: base.addingTimeInterval(Double(index) * 60), temperatureInC: Measurement(value: Double(index), unit: .celsius)))
        }

        let newest = try await repository.getHistory(forAny: [first, second], startDate: nil, limit: 3)
        XCTAssertEqual(newest.compactMap { $0.temperatureInC?.value }, [4, 3, 1])
        XCTAssertEqual(newest.map(\.key), [second, first, second])

        let since = try await repository.getHistory(forAny: [first, third], startDate: base.addingTimeInterval(120), limit: 10)
        XCTAssertEqual(since.compactMap { $0.temperatureInC?.value }, [5, 3, 2])
        let none = try await repository.getHistory(forAny: [], startDate: nil, limit: 10)
        XCTAssertTrue(none.isEmpty)
    }

    /// `historyPage` pages through changes that share a microsecond at the page edge without losing one: the cursor is exact
    /// to the microsecond, whatever mysql-nio does to the bound `Date`.
    func testHistoryPagesKeepTiedChangesAtTheEdge() async throws {
        let repository = app.entityStorageDbRepository
        let tied = try await key("Tied", .temperatureSensor)
        let other = try await key("Other", .temperatureSensor)
        // 0.123457 is not a double: a naive cursor date truncates to 0.123456 and misses the tie.
        let instant = Date(timeIntervalSince1970: 1_800_000_000.123457)
        for index in 0..<5 {
            try await repository.add(EntityStorageItem(key: tied, timestamp: instant, temperatureInC: Measurement(value: Double(index * 10), unit: .celsius)))
        }
        try await repository.add(EntityStorageItem(key: other, timestamp: instant, temperatureInC: Measurement(value: 5, unit: .celsius)))

        var seen: [Double] = []
        var cursor: HistoryCursor?
        repeat {
            let found = try await repository.historyPage(of: tied, start: instant.addingTimeInterval(-10), end: instant.addingTimeInterval(10), after: cursor, limit: 2, sampleSeconds: nil, includePrevious: false)
            let page = try XCTUnwrap(found)
            seen += page.changes.compactMap { $0.value }.compactMap { if case .number(let number) = $0 { number } else { nil } }
            cursor = page.hasMore ? page.changes.last.map(HistoryCursor.init) : nil
        } while cursor != nil
        XCTAssertEqual(seen.sorted(), [0, 10, 20, 30, 40])

        let unknown = PropertyKey(function: FunctionID(UUID()), type: .temperatureSensor)
        let requests = [HistoryPageRequest(key: other, cursor: nil), HistoryPageRequest(key: unknown, cursor: nil), HistoryPageRequest(key: tied, cursor: nil)]
        let batch = try await repository.historyPages(for: requests, start: instant.addingTimeInterval(-10), end: instant.addingTimeInterval(10), limit: 10, sampleSeconds: nil, includePrevious: false)
        XCTAssertEqual(batch.map { $0?.changes.count }, [1, nil, 5], "one read for all keys, in request order, an unknown key is nil")
    }

    /// Sampling is done by MySQL and pages like the full history: whatever the page size, each bucket of the range comes once,
    /// with its newest change, and equals what the in-memory rule picks.
    func testSampledHistoryPagesOneChangePerBucket() async throws {
        let repository = app.entityStorageDbRepository
        let meter = try await key("Meter", .temperatureSensor)
        let other = try await key("Other", .temperatureSensor)
        let day = Date(timeIntervalSince1970: 1_799_971_200)   // a full UTC day, so a bucket start for every length below
        func at(_ seconds: Double) -> Double { day.timeIntervalSince1970 + seconds }
        // before the range | first bucket, clipped by the start | tied at a bucket's last microsecond | exactly on a bucket start | an empty bucket | the end is exclusive
        let rows: [(Double, Double)] = [(-90_000, 1), (-10, 2), (1_799, 3), (1_800, 4), (3_599.999999, 5), (3_599.999999, 6), (3_600, 7), (7_199.5, 8), (14_400.123457, 9), (14_400.123457, 10), (20_000, 11), (21_600, 12)]
        for (offset, value) in rows { try await insertChange(meter, at: at(offset), .number(value)) }
        try await insertChange(other, at: at(5_000), .number(99))
        let start = day.addingTimeInterval(1_800)
        let end = day.addingTimeInterval(21_600)

        func pages(size: Int, sampleSeconds: Int) async throws -> (values: [Double], last: StoredHistoryPage?, first: StoredHistoryPage?) {
            var values: [Double] = []
            var cursor: HistoryCursor?
            var first: StoredHistoryPage?
            while true {
                let found = try await repository.historyPage(of: meter, start: start, end: end, after: cursor, limit: size, sampleSeconds: sampleSeconds, includePrevious: true)
                let page = try XCTUnwrap(found)
                first = first ?? page
                values += page.changes.compactMap { change in
                    guard case .number(let number)? = change.value else { return nil }
                    return number
                }
                XCTAssertLessThanOrEqual(page.changes.count, size)
                XCTAssertLessThan(values.count, 20, "a bucket came twice")
                guard page.hasMore, values.count < 20 else { return (values, page, first) }
                XCTAssertNil(page.previous, "the state before the range comes with the last page only")
                cursor = page.changes.last.map(HistoryCursor.init)
            }
        }

        for size in [1, 2, 3, 100] {
            let hourly = try await pages(size: size, sampleSeconds: 3_600)
            XCTAssertEqual(hourly.values, [11, 10, 8, 6], "page size \(size)")
            XCTAssertEqual(hourly.last?.previous?.value, .number(3), "not sampled, whatever its bucket")
            XCTAssertEqual(hourly.first?.lastReport, day.addingTimeInterval(21_600), "the newest change, also after the range")
            let daily = try await pages(size: size, sampleSeconds: 86_400)
            XCTAssertEqual(daily.values, [11], "page size \(size)")
        }
        let empty = try await repository.historyPage(of: meter, start: day.addingTimeInterval(7_200), end: day.addingTimeInterval(10_000), after: nil, limit: 5, sampleSeconds: 3_600, includePrevious: true)
        XCTAssertEqual(empty?.changes, [])
        XCTAssertEqual(empty?.previous?.value, .number(8))
    }

    /// A change read back from `DATETIME(6)` is the one held in memory: the full history lists it once.
    func testFullHistoryListsAChangeOnceAfterItWasStored() async throws {
        let repository = app.entityStorageDbRepository
        let homeManager = await HomeManager(getAdapter: { nil },
                                            storageRepo: repository,
                                            notificationSender: SilentSender(),
                                            location: Location(latitude: 52.52, longitude: 13.405))
        let id = try await key("Sensor", .temperatureSensor)
        let timestamp = Date(timeIntervalSince1970: 1_800_000_000.123_456_789)  // more digits than DATETIME(6) keeps
        await homeManager.addEntityHistory(EntityStorageItem(key: id, timestamp: timestamp, temperatureInC: Measurement(value: 20, unit: .celsius)))
        // the persist queue writes asynchronously: poll the database, bounded
        var stored: [EntityStorageItem] = []
        for _ in 0..<500 where stored.isEmpty {
            stored = try await repository.getHistory(for: id, startDate: nil, endDate: nil, cursor: nil, limit: 10)
            if stored.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        }

        let history = await homeManager.getFullEntityHistory(with: id, limit: 10)

        XCTAssertEqual(history.count, 1)
    }

    /// A text longer than its column is cut instead of failing the insert.
    func testOverlongTextsAreCutToTheColumnWidth() async throws {
        let journal = app.journalRepository
        let long = String(repeating: "ä", count: 2_000)
        try await journal.addPush(JournalPush(timestamp: Date(timeIntervalSince1970: 1_000), runId: nil, title: long, message: long, pushId: "p"))
        let entity = EntityDbItem(key: try await key("Color", .color))
        try await entity.save(on: app.db)
        try await EntityChangeDbItem(entityId: entity.requireID(), timestamp: Date(timeIntervalSince1970: 1_000), value: .text(long), origin: "homekit").save(on: app.db)

        let pushes = try await journal.pushes(runId: nil)
        XCTAssertEqual(pushes.first?.title.unicodeScalars.count, JournalDbItem.titleLimit)
        XCTAssertEqual(pushes.first?.message.unicodeScalars.count, JournalDbItem.detailLimit)
        let change = try await EntityChangeDbItem.query(on: app.db).first()
        XCTAssertEqual(change?.text?.unicodeScalars.count, EntityChangeDbItem.textLimit)
    }

    /// The journal cleanup deletes in batches per kind, keeps heating commands and newer rows, and ends.
    func testJournalCleanupDeletesMoreThanOneBatchAndKeepsWhatStays() async throws {
        let journal = app.journalRepository
        let kitchen = try await key("Radiator", .targetTemperature)
        let old = Date(timeIntervalSince1970: 1_000)
        let pushes = (0...2 * JournalDbRepository.deleteBatchSize).map { _ in
            JournalDbItem(JournalPush(timestamp: old, runId: nil, title: "t", message: "m", pushId: "p"))
        }
        for chunk in stride(from: 0, to: pushes.count, by: 2_000) {
            try await pushes[chunk..<min(chunk + 2_000, pushes.count)].create(on: app.db)
        }
        let run = AutomationRun(automationName: "Old", startedAt: old, trigger: AutomationTrigger(kind: .time, key: nil, summary: "s"), outcome: .completed)
        try await journal.add(run)
        try await journal.addCommand(ActionLogItem(timestamp: old, action: .setTargetTemperature(kitchen, celsius: 21), reason: .plan))
        try await journal.addCommand(ActionLogItem(timestamp: old, action: .setTargetTemperature(kitchen, celsius: 18)))
        try await journal.addPush(JournalPush(timestamp: Date(), runId: nil, title: "new", message: "m", pushId: "p"))

        try await journal.deleteEntries(olderThan: Date().addingTimeInterval(-60))

        let remainingPushes = try await journal.pushes(runId: nil)
        XCTAssertEqual(remainingPushes.map(\.title), ["new"])
        let remainingRuns = try await journal.latestRunPerAutomation()
        XCTAssertTrue(remainingRuns.isEmpty)
        let commands = try await journal.commands(limit: nil, runId: nil)
        XCTAssertEqual(commands.map(\.reason), [.plan])
    }

    // MARK: - schema

    private func columns(_ query: SQLQueryString) async throws -> [String] {
        let sql = try XCTUnwrap(app.db as? SQLDatabase)
        return try await sql.raw(query).all().map { try $0.decode(column: "v", as: String.self) }
    }

    /// The indexes of the big table are exactly the primary key and the two named ones: the foreign key made no extra one.
    func testEntityChangesHasExactlyTheExpectedIndexes() async throws {
        let names = try await columns("SELECT DISTINCT INDEX_NAME AS v FROM information_schema.statistics WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'entityChanges'")
        XCTAssertEqual(names.sorted(), ["PRIMARY", "idx_entityChanges_entity_timestamp", "idx_entityChanges_timestamp_entity"])
        let covering = try await columns("SELECT COLUMN_NAME AS v FROM information_schema.statistics WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'entityChanges' AND INDEX_NAME = 'idx_entityChanges_timestamp_entity' ORDER BY SEQ_IN_INDEX")
        XCTAssertEqual(covering, ["timestamp", "entityId"])
    }

    func testJournalIndexesMatchTheQueries() async throws {
        let names = try await columns("SELECT DISTINCT INDEX_NAME AS v FROM information_schema.statistics WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'journal'")
        XCTAssertEqual(names.sorted(), ["PRIMARY", "idx_journal_kind_owner_timestamp", "idx_journal_kind_timestamp", "idx_journal_kind_title_timestamp", "idx_journal_runId"])
        let owner = try await columns("SELECT COLUMN_NAME AS v FROM information_schema.statistics WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'journal' AND INDEX_NAME = 'idx_journal_kind_owner_timestamp' ORDER BY SEQ_IN_INDEX")
        XCTAssertEqual(owner, ["kind", "entityOwnerId", "timestamp"])
    }

    func testChangeKeyIsABigIntAndTextColumnsAreBinaryCollated() async throws {
        let type = try await columns("SELECT DATA_TYPE AS v FROM information_schema.columns WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'entityChanges' AND COLUMN_NAME = 'id'")
        XCTAssertEqual(type, ["bigint"])
        let collations = try await columns("SELECT DISTINCT COLLATION_NAME AS v FROM information_schema.columns WHERE TABLE_SCHEMA = 't' AND TABLE_NAME <> '_fluent_migrations' AND COLLATION_NAME IS NOT NULL")
        XCTAssertEqual(collations, ["utf8mb4_0900_bin"])
        let weather = try await columns("SELECT DATA_TYPE AS v FROM information_schema.columns WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'weatherHours' AND COLUMN_NAME = 'temperature2mC'")
        XCTAssertEqual(weather, ["double"])
        let kind = try await columns("SELECT CHARACTER_MAXIMUM_LENGTH AS v FROM information_schema.columns WHERE TABLE_SCHEMA = 't' AND TABLE_NAME = 'journal' AND COLUMN_NAME = 'kind'")
        XCTAssertEqual(kind, ["16"])
    }

    func testAChangeWithoutNumberAndTextIsRefused() async throws {
        let entity = EntityDbItem(key: try await key("Lamp", .switcher))
        try await entity.save(on: app.db)
        let empty = try EntityChangeDbItem(entityId: entity.requireID(), timestamp: Date(timeIntervalSince1970: 1), value: .number(1), origin: "homekit")
        empty.number = nil

        do {
            try await empty.save(on: app.db)
            XCTFail("the check constraint should refuse a row without a value")
        } catch {
            XCTAssertNotNil(error)
        }
    }

    func testAnEntityWithChangesCannotBeDeleted() async throws {
        let id = try await key("Lamp", .switcher)
        try await app.entityStorageDbRepository.add(EntityStorageItem(key: id, timestamp: Date(timeIntervalSince1970: 1), isDeviceOn: true))
        let entity = try await EntityDbItem.query(on: app.db).first()

        do {
            try await XCTUnwrap(entity).delete(on: app.db)
            XCTFail("the foreign key should refuse the delete (RESTRICT)")
        } catch {
            XCTAssertNotNil(error)
        }
    }

    /// A property exists once per level and type (the unique key over the generated `ownerId`), and every row hangs on
    /// exactly one level.
    func testAPropertyExistsOncePerLevelAndTypeAndHangsOnOneLevel() async throws {
        let lamp = try await key("Lamp", .switcher)
        try await EntityDbItem(key: lamp).save(on: app.db)

        do {
            try await EntityDbItem(key: lamp).save(on: app.db)
            XCTFail("a second row of one property must be refused")
        } catch {
            // expected: UNIQUE (ownerId, characteristicType)
        }
        // Another type of the function and the same type on a room or a home are other properties.
        try await EntityDbItem(key: PropertyKey(owner: lamp.owner, type: .brightness)).save(on: app.db)
        try await EntityDbItem(key: PropertyKey(room: try await room("Bad"), type: .switcher)).save(on: app.db)
        try await EntityDbItem(key: PropertyKey(home: try await home(), type: .switcher)).save(on: app.db)

        let without = EntityDbItem()
        without.characteristicType = CharacteristicsType.switcher.rawValue
        do {
            try await without.save(on: app.db)
            XCTFail("a row without a level must be refused")
        } catch {
            // expected: the generated ownerId is NOT NULL
        }
        let both = EntityDbItem(key: PropertyKey(owner: lamp.owner, type: .lock))
        both.homeId = try await home().raw
        do {
            try await both.save(on: app.db)
            XCTFail("a row on two levels must be refused")
        } catch {
            // expected: chk_entities_one_level
        }
        let rows = try await EntityDbItem.query(on: app.db).count()
        XCTAssertEqual(rows, 4)
    }

    // MARK: - query plans

    /// The `EXPLAIN FORMAT=JSON` text of a statement. The tests below assert that an index serves a query without a
    /// sort, so a later schema edit cannot silently drop one. On tables this small the optimizer picks any index, so the
    /// journal queries force the index under test: a missing or unfitting index then fails the plan. It goes through the driver's text
    /// protocol: over the prepared-statement path `sql.raw` uses, MySQLNIO returns no rows for an EXPLAIN.
    private func plan(_ statement: String) async throws -> String {
        let mysql = try XCTUnwrap(app.db as? MySQLDatabase)
        let rows = try await mysql.simpleQuery("EXPLAIN FORMAT=JSON " + statement).get()
        let row = try XCTUnwrap(rows.first, "EXPLAIN returned no rows for \(statement)")
        return try XCTUnwrap(row.column("EXPLAIN")?.string)
    }

    func testQueryPlansUseTheIndexes() async throws {
        let id = try await key("Lamp", .switcher)
        try await app.entityStorageDbRepository.add(EntityStorageItem(key: id, timestamp: Date(timeIntervalSince1970: 1), isDeviceOn: true))
        try await app.journalRepository.addCommand(ActionLogItem(timestamp: Date(timeIntervalSince1970: 1), action: .setTargetTemperature(id, celsius: 21), reason: .plan))
        let history = try await plan("SELECT * FROM entityChanges WHERE entityId = UNHEX(REPEAT('00', 16)) AND timestamp < '2030-01-01' ORDER BY timestamp DESC, id DESC LIMIT 10")
        XCTAssertTrue(history.contains("idx_entityChanges_entity_timestamp"), history)
        XCTAssertFalse(history.contains("\"Sort"), history)
        let newest = try await plan("SELECT newest.id FROM entities e, LATERAL (SELECT c.id FROM entityChanges c WHERE c.entityId = e.id ORDER BY c.timestamp DESC, c.id DESC LIMIT 1) AS newest")
        XCTAssertTrue(newest.contains("idx_entityChanges_entity_timestamp"), newest)
        let heating = try await plan("SELECT * FROM journal FORCE INDEX (idx_journal_kind_owner_timestamp) WHERE kind = 'command' AND entityOwnerId = UNHEX(REPEAT('00', 16)) AND timestamp >= '2020-01-01' ORDER BY timestamp")
        XCTAssertTrue(heating.contains("idx_journal_kind_owner_timestamp"), heating)
        XCTAssertFalse(heating.contains("\"Sort"), heating)
        let cleanup = try await plan("SELECT * FROM journal FORCE INDEX (idx_journal_kind_timestamp) WHERE kind = 'push' AND timestamp < '2020-01-01' ORDER BY timestamp LIMIT 5000")
        XCTAssertTrue(cleanup.contains("idx_journal_kind_timestamp"), cleanup)
        XCTAssertFalse(cleanup.contains("\"Sort"), cleanup)
        let runs = try await plan("SELECT * FROM journal FORCE INDEX (idx_journal_kind_title_timestamp) WHERE kind = 'run' AND title = 'x' ORDER BY timestamp DESC LIMIT 1")
        XCTAssertTrue(runs.contains("idx_journal_kind_title_timestamp"), runs)
        XCTAssertFalse(runs.contains("\"Sort"), runs)
    }

    // MARK: - job state

    func testJobStateSurvivesANewStorageObjectAndIsKeptPerJob() async throws {
        let app = try XCTUnwrap(app)
        struct Snapshot: Codable, Equatable { var pulses: Int; var boot: Date }
        let boot = Date(timeIntervalSince1970: 1_800_000_000)
        let gas = JobState(jobName: "gas", storage: DbJobStateStorage(database: { app.db }))
        let water = JobState(jobName: "water", storage: DbJobStateStorage(database: { app.db }))
        let none = await gas.load(Snapshot.self)
        XCTAssertNil(none)
        try await gas.save(Snapshot(pulses: 1, boot: boot))
        try await gas.save(Snapshot(pulses: 2, boot: boot))
        // A fresh storage object, as after a server restart.
        let restarted = JobState(jobName: "gas", storage: DbJobStateStorage(database: { app.db }))
        let loaded = await restarted.load(Snapshot.self)
        XCTAssertEqual(loaded, Snapshot(pulses: 2, boot: boot))
        let other = await water.load(Snapshot.self)
        XCTAssertNil(other)
        try await water.save(["text": "old shape"])
        let undecodable = await water.load(Snapshot.self)
        XCTAssertNil(undecodable)
        let sql = try XCTUnwrap(app.db as? any SQLDatabase)
        let rows = try await sql.raw("SELECT jobName FROM jobStates").all()
        XCTAssertEqual(rows.count, 2)
    }

    // MARK: - weather

    func testWeatherUpsertOverwritesAnHourWithTheNewerFetch() async throws {
        let app = try XCTUnwrap(app)
        let repository = WeatherHourDbRepository(database: { app.db })
        let hour = Date(timeIntervalSince1970: 1_794_654_000)
        let forecast = WeatherHour(locationKey: "52.5,13.4",
                                   hour: hour,
                                   fetchedAt: hour.addingTimeInterval(-86_400),
                                   temperature2mC: 7.5,
                                   relativeHumidity2mPercent: 80,
                                   cloudCoverPercent: 100,
                                   windDirection10mDeg: 270,
                                   shortwaveRadiationWm2: 12,
                                   isDay: true)
        var observed = forecast
        observed.fetchedAt = hour.addingTimeInterval(3600)
        observed.temperature2mC = 8.25
        observed.cloudCoverPercent = nil
        var next = forecast
        next.hour = hour.addingTimeInterval(3600)

        try await repository.upsert([forecast])
        try await repository.upsert([observed, next])

        let rows = try await repository.hours(locationKey: "52.5,13.4")
        XCTAssertEqual(rows, [observed, next])
    }

    func testLatestOutdoorTemperatureIsTheCurrentHoursReadingNotAForecast() async throws {
        let app = try XCTUnwrap(app)
        let repository = WeatherHourDbRepository(database: { app.db })
        let hour = Date(timeIntervalSince1970: 1_794_654_000)
        func reading(_ location: String, hoursFromNow offset: Double, _ temperature: Double?) -> WeatherHour {
            WeatherHour(locationKey: location,
                        hour: hour.addingTimeInterval(offset * 3600),
                        fetchedAt: hour,
                        temperature2mC: temperature)
        }
        let now = hour.addingTimeInterval(20 * 60)

        let before = try await repository.latestTemperature(locationKey: "52.5,13.4", at: now)
        XCTAssertNil(before)

        try await repository.upsert([
            reading("52.5,13.4", hoursFromNow: -2, 5),
            reading("52.5,13.4", hoursFromNow: -1, 6.5),
            reading("52.5,13.4", hoursFromNow: 0, nil),
            reading("52.5,13.4", hoursFromNow: 1, 9),
            reading("48.1,11.6", hoursFromNow: 0, 12)
        ])

        let latest = try await repository.latestTemperature(locationKey: "52.5,13.4", at: now)
        XCTAssertEqual(latest, 6.5)
    }

    func testHeatingCommandsAreQueryableByFunctionAndTimeRange() async throws {
        let repository = app.journalRepository
        let kitchen = try await key("Kitchen Thermo", .targetTemperature)
        let bath = try await key("Bath Thermo", .targetTemperature)
        func command(_ id: PropertyKey, at seconds: Double, reason: HeatingWriteReason?) -> ActionLogItem {
            ActionLogItem(timestamp: Date(timeIntervalSince1970: seconds), action: .setTargetTemperature(id, celsius: 21), reason: reason)
        }
        try await repository.addCommand(command(kitchen, at: 3_000, reason: .system))
        try await repository.addCommand(command(kitchen, at: 1_000, reason: .plan))
        try await repository.addCommand(command(kitchen, at: 2_000, reason: .window))
        try await repository.addCommand(command(kitchen, at: 2_500, reason: nil))
        try await repository.addCommand(command(bath, at: 2_000, reason: .plan))
        let kitchenFunctions = Set([try XCTUnwrap(kitchen.function)])

        let all = try await repository.heatingWrites(functions: kitchenFunctions, startDate: nil, endDate: nil)
        XCTAssertEqual(all.map(\.reason), [.plan, .window, .system])
        XCTAssertEqual(all.first?.value, 21)
        let both = try await repository.heatingWrites(functions: kitchenFunctions.union([try XCTUnwrap(bath.function)]), startDate: nil, endDate: nil)
        XCTAssertEqual(both.count, 4)
        let lastPerRadiator = try await repository.lastHeatingWrites()
        XCTAssertEqual(Set(lastPerRadiator.map(\.key)), [kitchen, bath])

        let ranged = try await repository.heatingWrites(functions: kitchenFunctions, startDate: Date(timeIntervalSince1970: 1_500), endDate: Date(timeIntervalSince1970: 3_000))
        XCTAssertEqual(ranged.map(\.reason), [.window])
    }

    func testJournalCleanupKeepsHeatingCommandsForGood() async throws {
        let journal = app.journalRepository
        let kitchen = try await key("Radiator", .targetTemperature)
        let old = Date(timeIntervalSince1970: 1_000)
        try await journal.addCommand(ActionLogItem(timestamp: old, action: .setTargetTemperature(kitchen, celsius: 21), reason: .plan))
        try await journal.addCommand(ActionLogItem(timestamp: old, action: .setTargetTemperature(kitchen, celsius: 18)))
        try await journal.addPush(JournalPush(timestamp: old, runId: nil, title: "t", message: "m", pushId: "p"))

        try await journal.deleteEntries(olderThan: Date())

        let commands = try await journal.commands(limit: nil, runId: nil)
        XCTAssertEqual(commands.map(\.reason), [.plan])
        let pushes = try await journal.pushes(runId: nil)
        XCTAssertTrue(pushes.isEmpty)
    }
}
