//
//  QueryValuesTests.swift
//  HomeAutomationKitTests
//

import Foundation
@testable import HAImplementations
import HAModels
import Testing

@Suite("QueryValues: the query automations")
@HomeManagerActor
struct QueryValuesTests {
    private let homeManager = MockHomeAdapter()

    @Test("a server start queries the properties of its kinds with the job's name as origin")
    func serverStartQueries() async throws {
        let automation = QueryValues.sensors()
        #expect(try await automation.shouldTrigger(with: .serverStarted, using: homeManager))

        try await automation.execute(using: homeManager)

        #expect(homeManager.queriedKinds == [[.batterySensor, .temperatureSensor, .relativeHumiditySensor]])
    }

    @Test("it triggers on its minute grid and not between")
    func minuteGrid() async throws {
        let automation = QueryValues.valves()
        let onGrid = Date(timeIntervalSince1970: 6000)        // minute 100, divisible by 5
        let offGrid = Date(timeIntervalSince1970: 6000 + 60)
        homeManager.queryAnswer = []

        #expect(try await automation.shouldTrigger(with: .time(date: onGrid), using: homeManager))
        #expect(try await !automation.shouldTrigger(with: .time(date: offGrid), using: homeManager))
    }

    @Test("a report or a deploy never triggers it")
    func noOtherTrigger() async throws {
        let item = EntityStorageItem(key: testKey(placeId: "r", name: "d", characteristicsName: nil, characteristic: .batterySensor), timestamp: Date())
        let automation = QueryValues.sensors()

        #expect(try await !automation.shouldTrigger(with: .change(entity: item), using: homeManager))
        #expect(try await !automation.shouldTrigger(with: .configDeployed, using: homeManager))
    }

    @Test("the built-ins do not record runs and skip while a run is going")
    func policy() {
        #expect(!QueryValues.sensors().recordsRuns)
        #expect(QueryValues.valves().lanePolicy == .skipWhileRunning)
    }
}
