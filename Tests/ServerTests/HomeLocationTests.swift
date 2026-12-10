//
//  HomeLocationTests.swift
//  HomeAutomation
//

import Foundation
import HAApplicationLayer
import HAImplementations
import HAModels
@testable import ServerKit
import Synchronization
import Testing

/// The location (weather, sunrise) belongs to a home: the configuration names it there (spec 001, ticket 007). There is no
/// standard location for a home the configuration does not name.
struct HomeLocationTests {
    private let farm = Location(latitude: 5, longitude: 6)
    private let flat = Location(latitude: 7, longitude: 8)

    @Test func theConfigurationNamesTheLocationAtTheHome() throws {
        let dto = ConfigDTO(homes: [HomeLocation(home: "Hof", location: farm)], automations: [])
        let decoded = try JSONDecoder().decode(ConfigDTO.self, from: JSONEncoder().encode(dto))
        #expect(decoded.homes == [HomeLocation(home: "Hof", location: farm)])
    }

    @Test func aConfigurationOfTheSingleLocationEraNamesNoHome() throws {
        let json = Data(#"{"location":{"latitude":1,"longitude":2},"automations":[]}"#.utf8)
        let decoded = try JSONDecoder().decode(ConfigDTO.self, from: json)
        #expect(decoded.homes.isEmpty)
    }

    @Test func aHomeWithoutAnEntryHasNoLocation() async {
        let service = HomeAutomationConfigService(homes: [HomeLocation(home: "Hof", location: farm)], persist: { _ in })
        #expect(await service.location(of: "Hof") == farm)
        #expect(await service.location(of: "Wohnung") == nil)
    }

    @Test func aDeployStoresAndAppliesTheLocationsOfTheHomes() async throws {
        let persisted = Mutex<Data?>(nil)
        let service = HomeAutomationConfigService(persist: { data in persisted.withLock { $0 = data } })

        try await service.save([], homes: [HomeLocation(home: "Hof", location: farm), HomeLocation(home: "Wohnung", location: flat)])

        let stored = try JSONDecoder().decode(ConfigDTO.self, from: try #require(persisted.withLock { $0 }))
        #expect(stored.homes.map(\.home) == ["Hof", "Wohnung"])
        #expect(await service.location(of: "Wohnung") == flat)
    }

    @Test func theHomeManagerAnswersTheLocationOfTheHomeAfterADeploy() async throws {
        let service = HomeAutomationConfigService(persist: { _ in })
        let homeManager = await HomeManager(getAdapter: { nil }, storageRepo: MemoryStorage(), notificationSender: SilentSender(), location: service)
        let automations = try AutomationService(using: homeManager, runs: NoRuns(), automations: [], repository: service)
        #expect(await homeManager.getLocation(of: "Hof") == nil)

        try await automations.deploy([], homes: [HomeLocation(home: "Hof", location: farm)])

        #expect(await homeManager.getLocation(of: "Hof") == farm)
        #expect(await homeManager.getLocation(of: "Wohnung") == nil)
    }

    @Test func aHomeWithoutALocationGetsNoOutdoorTemperatureAndNoSunEvents() async throws {
        let reports = Mutex<Int>(0)
        var job = OutdoorTemperatureJob(location: HomeAutomationConfigService(persist: { _ in }),
                                        hours: NoHours(),
                                        homes: { ["Wohnung"] },
                                        outdoorKey: { _ in nil },
                                        report: { _, _, _ in reports.withLock { $0 += 1 }; return true })
        job.fetch = { _ in Issue.record("nothing is fetched without a location"); return Data() }
        try await job.run(JobRunContext(plannedAt: Date(), startedAt: Date(timeIntervalSince1970: 0)))
        #expect(reports.withLock { $0 } == 0)

        let (stream, continuation) = AsyncStream<HomeInput>.makeStream()
        let clock = ClockJob(location: HomeAutomationConfigService(persist: { _ in }),
                             homes: { ["Wohnung"] },
                             homeEventSink: HomeEventSink(continuation: continuation, gauge: EventLoopGauge()))
        try await clock.run(JobRunContext(plannedAt: Date(timeIntervalSince1970: 1_794_614_400), startedAt: Date(timeIntervalSince1970: 0)))
        continuation.finish()
        for await input in stream {
            if case .event(let event) = input, case .time = event { continue }
            Issue.record("no sun event without a location")
        }
    }
}

private struct NoHours: WeatherHourStoring {
    func upsert(_ hours: [WeatherHour]) async throws {}
}
