//
//  HistoryMovePlannerTests.swift
//  HomeAutomationServer
//

import Foundation
@testable import HAHomeKitModels
@testable import HAModels
@testable import ServerKit
import Testing

/// The seam "entities, inventory and directory in, plan out" of the move of the histories: what is assigned, what Julian
/// must confirm, what stays an orphan, and which placements move.
struct HistoryMovePlannerTests {
    typealias Fixture = HistoryMoveFixture

    /// One directory and one list of entities per test, so ids stay the same between two plans.
    private let inventory = Fixture.inventory()
    private let entities = Fixture.entities()

    private func plan(confirmed: [UUID: UUID] = [:],
                      options: HistoryMoveOptions = HistoryMoveOptions(fireplaceRoom: "Wohnzimmer"),
                      directory: DirectorySnapshot? = nil,
                      inventory: HomeKitInventory? = nil,
                      extra: [MoveEntity] = []) async throws
        -> (plan: HistoryMovePlan, directory: DirectorySnapshot) {
        let inventory = inventory ?? self.inventory
        let directory = try await { () async throws -> DirectorySnapshot in
            if let directory { return directory }
            return try await Fixture.directory(inventory)
        }()
        let result = HistoryMovePlanner.plan(entities: entities + extra, inventory: Fixture.rows(inventory), directory: directory, options: options, confirmed: confirmed)
        return (result, directory)
    }

    private func function(named name: String, of device: String, in directory: DirectorySnapshot) throws -> DirectoryFunction {
        let deviceID = try #require(directory.devices.first { $0.name == device }).id
        return try #require(directory.functions.first { $0.deviceID == deviceID && $0.name == name })
    }

    @Test("Room and accessory name give the function directly")
    func directAssignment() async throws {
        let (plan, directory) = try await plan()

        let motion = try function(named: "Motion", of: "Eve Motion", in: directory)
        let battery = try function(named: "Battery", of: "Eve Motion", in: directory)
        let targets = Dictionary(uniqueKeysWithValues: plan.assignments.filter { $0.how == .direct }.map { ($0.entity.characteristicType + ($0.entity.characteristicsName ?? ""), $0.target) })
        #expect(targets["motionSensorMotion"] == .function(motion.id))
        #expect(targets["batterySensorBattery"] == .function(battery.id))
    }

    @Test("An entity whose accessory stands in another room is only a proposal until it is confirmed")
    func nameOnlyIsProposed() async throws {
        let (plan, directory) = try await plan()

        let proposal = try #require(plan.proposals.first)
        #expect(plan.proposals.count == 1)
        #expect(proposal.entity.name == "Temperatur Sensor")
        #expect(proposal.entity.changeCount == 3500)
        #expect(proposal.deviceRoom == "Küche")
        #expect(proposal.functionID == (try function(named: "Temperature", of: "Temperatur Sensor", in: directory)).id)
        #expect(!plan.assignments.contains { $0.entity.id == proposal.entity.id })
    }

    @Test("A confirmed match by name is assigned; a confirmation for another function is rejected")
    func confirmation() async throws {
        let (first, directory) = try await plan()
        let proposal = try #require(first.proposals.first)

        let confirmed = try await plan(confirmed: [proposal.entity.id: proposal.functionID], directory: directory).plan
        #expect(confirmed.proposals.isEmpty)
        #expect(confirmed.assignments.contains { $0.entity.id == proposal.entity.id && $0.how == .confirmedByName && $0.target == .function(proposal.functionID) })

        let battery = try function(named: "Battery", of: "Temperatur Sensor", in: directory)
        let stale = try await plan(confirmed: [proposal.entity.id: battery.id], directory: directory).plan
        #expect(stale.proposals.count == 1)
        #expect(stale.rejectedConfirmations == [proposal.entity.id])
    }

    @Test("An entity without a device hangs on a function without a device")
    func orphans() async throws {
        let (plan, _) = try await plan()

        let orphaned = try #require(plan.orphanedFunctions.first { $0.entities.contains { $0.name == "Alter Sensor" } })
        #expect(orphaned.function.deviceID == nil)
        #expect(orphaned.entities.first?.changeCount == 120)
        let assignment = try #require(plan.assignments.first { $0.entity.name == "Alter Sensor" })
        #expect(assignment.target == .function(orphaned.function.id))
        #expect(assignment.how == .orphaned)
        #expect(!plan.orphans.contains { $0.entity.name == "Alter Sensor" })
    }

    @Test("The Rainbird zones that share one history are listed as mixed and go to the zone the row names")
    func mixedHistory() async throws {
        let (plan, directory) = try await plan()

        let mixed = try #require(plan.mixed.first)
        #expect(plan.mixed.count == 1)
        #expect(mixed.entity.name == "Rainbird")
        #expect(mixed.functionNames == ["Zone 1", "Zone 2", "Zone 3", "Zone 4"])
        #expect(mixed.assignedFunctionID == (try function(named: "Zone 3", of: "Rainbird", in: directory)).id)
    }

    @Test("Server-owned values hang on the home, the room, the contact and the fireplace room")
    func serverOwned() async throws {
        let (plan, directory) = try await plan()
        let home = try #require(directory.homes.first).id
        func room(_ name: String) throws -> UUID { try #require(directory.rooms.first { $0.name == name }).id }
        func target(_ name: String, _ type: CharacteristicsType) throws -> MoveTarget {
            try #require(plan.assignments.first { $0.entity.placeId == "server" && $0.entity.name == name && $0.entity.characteristicType == type.rawValue }).target
        }

        #expect(try target("outdoor", .temperatureSensor) == .home(home))
        #expect(try target("electricityPrice", .energyPrice) == .home(home))
        #expect(try target("fireplace", .switcher) == .room(try room("Wohnzimmer")))
        #expect(try target("fireplace", .deadline) == .room(try room("Wohnzimmer")))
        #expect(try target("Bad", .targetTemperature) == .room(try room("Bad")))
        #expect(try target("Bad/Fenster Bad", .deadline) == .function(try function(named: "Contact", of: "Fenster Bad", in: directory).id))
        #expect(plan.assignments.filter { $0.how == .serverOwned }.count == 6)
    }

    @Test("The fireplace rows get the types of the room: the switch becomes fireplaceState, the deadline fireplaceQuestion")
    func fireplaceTypesAreRenamed() async throws {
        let (plan, directory) = try await plan()
        let livingRoom = try #require(directory.rooms.first { $0.name == "Wohnzimmer" }).id
        func fireplace(_ type: CharacteristicsType) throws -> HistoryMovePlan.Assignment {
            try #require(plan.assignments.first { $0.entity.name == "fireplace" && $0.entity.characteristicType == type.rawValue })
        }

        let state = try fireplace(.switcher)
        let question = try fireplace(.deadline)
        #expect(state.characteristicType == CharacteristicsType.fireplaceState.rawValue)
        #expect(question.characteristicType == CharacteristicsType.fireplaceQuestion.rawValue)
        #expect(state.target == .room(livingRoom) && question.target == .room(livingRoom))
        // Every other row keeps its type, the plan target and the window deadline of the server-owned ones included.
        for assignment in plan.assignments where assignment.entity.name != "fireplace" {
            #expect(assignment.characteristicType == assignment.entity.characteristicType, "\(assignment.entity.name)")
        }
        #expect(plan.assignments.filter { $0.how == .serverOwned }.count == 6)
    }

    @Test("Rows that would land on the same level and type: the newest value keeps it, the others are listed to be merged")
    func conflictingRowsAreOrphans() async throws {
        // A device renamed in HomeKit left a second row of its battery behind, with an older last value.
        let renamed = Fixture.entity("Flur", "Eve Motion", .batterySensor, service: "Motion", from: 1, to: 50, changes: 7)
        let (plan, directory) = try await plan(extra: [renamed])

        let battery = try function(named: "Battery", of: "Eve Motion", in: directory)
        let current = try #require(entities.first { $0.name == "Eve Motion" && $0.characteristicType == CharacteristicsType.batterySensor.rawValue })
        let winner = try #require(plan.assignments.first { $0.target == .function(battery.id) && $0.entity.characteristicType == CharacteristicsType.batterySensor.rawValue })
        #expect(winner.entity.id == current.id)
        #expect(!plan.assignments.contains { $0.entity.id == renamed.id })
        let orphan = try #require(plan.orphans.first { $0.entity.id == renamed.id })
        #expect(orphan.reason.contains("zusammenführen"))
        #expect(orphan.reason.contains("Eve Motion"))
        #expect(!plan.orphanedFunctions.contains { $0.entities.contains { $0.id == renamed.id } })
        // The rows of other functions and other types are no conflict.
        #expect(plan.orphans.count == 1)
        #expect(plan.assignments.count == entities.count - plan.proposals.count)
    }

    @Test("The row with the newer value wins the property, whichever is listed first")
    func newerRowWinsTheConflict() async throws {
        let newer = Fixture.entity("Flur", "Eve Motion", .batterySensor, service: "Motion", from: 1, to: 150, changes: 7)
        let (plan, directory) = try await plan(extra: [newer])

        let battery = try function(named: "Battery", of: "Eve Motion", in: directory)
        let winner = try #require(plan.assignments.first { $0.target == .function(battery.id) && $0.entity.characteristicType == CharacteristicsType.batterySensor.rawValue })
        #expect(winner.entity.id == newer.id)
        let older = try #require(plan.orphans.first { $0.entity.name == "Eve Motion" })
        #expect(older.entity.id != newer.id)
        #expect(older.entity.changeCount == 50)
    }

    @Test("The fireplace state and question of one room do not collide, two rows of the state do")
    func fireplaceConflicts() async throws {
        let (plain, _) = try await plan()
        #expect(plain.orphans.isEmpty)

        let second = Fixture.entity("server", "fireplace", .switcher, from: 0, to: 50, changes: 3)
        let (plan, _) = try await plan(extra: [second])
        let orphan = try #require(plan.orphans.first)
        #expect(plan.orphans.count == 1 && orphan.entity.id == second.id)
        #expect(plan.assignments.filter { $0.characteristicType == CharacteristicsType.fireplaceState.rawValue }.count == 1)
    }

    @Test("Without a fireplace room the fireplace is listed as unresolved, and with two homes the home must be named")
    func serverOwnedNeedsOptions() async throws {
        let (plan, _) = try await plan(options: HistoryMoveOptions())
        #expect(plan.orphans.filter { $0.entity.name == "fireplace" }.count == 2)

        let inventory = HomeKitInventory(homes: Fixture.inventory().homes + Fixture.inventory(home: "Ferienhaus").homes)
        let twoHomes = try await self.plan(inventory: inventory)
        #expect(twoHomes.plan.orphans.contains { $0.entity.name == "outdoor" && $0.reason.contains("--home") })

        let named = try await self.plan(options: HistoryMoveOptions(homeName: "Zuhause", fireplaceRoom: "Wohnzimmer"), inventory: inventory)
        #expect(named.plan.assignments.contains { $0.entity.name == "outdoor" && $0.how == .serverOwned })
    }

    @Test("The valve and the offset of a Matter thermostat have no characteristic in HomeKit: they go to its heating service")
    func matterThermostatProperties() async throws {
        let valve = Fixture.entity("Schlafzimmer", "Eve Thermo", .valvePosition, service: "Thermo", changes: 700)
        let offset = Fixture.entity("Schlafzimmer", "Eve Thermo", .temperatureCalibration, service: "Thermo", changes: 4)
        let (plan, directory) = try await plan(extra: [valve, offset])

        let thermo = try function(named: "Thermo", of: "Eve Thermo", in: directory)
        for entity in [valve, offset] {
            let assignment = try #require(plan.assignments.first { $0.entity.id == entity.id })
            #expect(assignment.target == .function(thermo.id))
            #expect(assignment.how == .direct)
        }
        #expect(plan.orphanedFunctions.isEmpty || !plan.orphanedFunctions.contains { $0.entities.contains { $0.id == valve.id } })
    }

    @Test("A dropped loser of a conflict still gets its ended placement in the room it stood in")
    func droppedLoserKeepsItsPlacement() async throws {
        // The sensor stood in the bedroom before the hallway: that row has the older last value and loses the property.
        let loser = Fixture.entity("Schlafzimmer", "Temperatur Sensor", .temperatureSensor, service: "Temperature", from: 5, to: 8, changes: 9)
        let (first, directory) = try await plan(extra: [loser])
        let functionID = try #require(first.proposals.first { $0.entity.placeId == "Flur" }).functionID
        let confirmed = Dictionary(uniqueKeysWithValues: first.proposals.map { ($0.entity.id, $0.functionID) })
        let (plan, _) = try await self.plan(confirmed: confirmed, directory: directory, extra: [loser])

        #expect(plan.orphans.contains { $0.entity.id == loser.id })
        #expect(!plan.assignments.contains { $0.entity.id == loser.id })
        let sensor = try #require(directory.devices.first { $0.name == "Temperatur Sensor" })
        let bedroom = try #require(directory.rooms.first { $0.name == "Schlafzimmer" })
        let ended = try #require(plan.placements.inserts.first { $0.deviceID == sensor.id && $0.roomID == bedroom.id })
        #expect(ended.from == Fixture.day(5))
        #expect(ended.until == Fixture.day(8))
        _ = functionID
    }

    @Test("The first placement begins with the first measurement, and a history in the old room becomes an ended placement there")
    func placements() async throws {
        let (first, directory) = try await plan()
        let proposal = try #require(first.proposals.first)
        let (plan, _) = try await self.plan(confirmed: [proposal.entity.id: proposal.functionID], directory: directory)

        let motionDevice = try #require(directory.devices.first { $0.name == "Eve Motion" })
        let motionPlacement = try #require(directory.placements.first { $0.deviceID == motionDevice.id })
        #expect(plan.placements.startMoves[motionPlacement.id] == Fixture.day(0))

        let sensor = try #require(directory.devices.first { $0.name == "Temperatur Sensor" })
        let sensorPlacement = try #require(directory.placements.first { $0.deviceID == sensor.id })
        let hallway = try #require(directory.rooms.first { $0.name == "Flur" })
        let ended = try #require(plan.placements.inserts.first { $0.deviceID == sensor.id })
        #expect(ended.roomID == hallway.id)
        #expect(ended.from == Fixture.day(10))
        #expect(ended.until == Fixture.day(60))
        // The kitchen begins where the hallway ends.
        #expect(plan.placements.startMoves[sensorPlacement.id] == Fixture.day(60))
    }

    @Test("The dry run's JSON is the confirmation: the entries left in nameOnly are the confirmed ones")
    func reportRoundTrip() async throws {
        let (plan, _) = try await plan()
        let report = HistoryMoveReport(plan)

        let confirmations = try HistoryMoveReport.confirmations(in: try report.json())

        let proposal = try #require(plan.proposals.first)
        #expect(confirmations == [proposal.entity.id: proposal.functionID])
        #expect(report.text().contains("Temperatur Sensor"))
        #expect(report.text().contains("Alter Sensor"))
        #expect(report.text().contains("Rainbird"))
    }
}
