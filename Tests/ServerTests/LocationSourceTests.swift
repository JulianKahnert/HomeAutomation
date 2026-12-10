//
//  LocationSourceTests.swift
//  HomeAutomation
//

import Foundation
import HAApplicationLayer
import HAModels
@testable import ServerKit
import Testing

/// A deploy with a new location counts at once: the jobs and the HomeManager read it per use, not at start.
struct LocationSourceTests {
    private let oldLocation = Location(latitude: 1, longitude: 2)
    private let newLocation = Location(latitude: 5, longitude: 6)
    private let response = Data(#"{"hourly":{"time":["2026-11-14T11:00"],"temperature_2m":[7.9]}}"#.utf8)

    private func service() -> HomeAutomationConfigService {
        HomeAutomationConfigService(homes: [HomeLocation(home: "Zuhause", location: oldLocation)], persist: { _ in })
    }

    @Test func aDeployChangesTheHomeManagersLocationWithoutRestart() async throws {
        let configService = service()
        let homeManager = await HomeManager(getAdapter: { nil },
                                            storageRepo: MemoryStorage(),
                                            notificationSender: SilentSender(),
                                            location: configService)
        let automations = try AutomationService(using: homeManager, runs: NoRuns(), automations: [], repository: configService)
        #expect(await homeManager.getLocation(of: "Zuhause") == oldLocation)

        try await automations.deploy([], homes: [HomeLocation(home: "Zuhause", location: newLocation)])

        #expect(await homeManager.getLocation(of: "Zuhause") == newLocation)
    }

    @Test func theOutdoorTemperatureJobFetchesAndKeysTheNewLocationAfterTheDeploy() async throws {
        let configService = service()
        let urls = URLs()
        let hours = Hours()
        var job = OutdoorTemperatureJob(location: configService, hours: hours, homes: { ["Zuhause"] })
        let data = response
        job.fetch = { url in
            await urls.add(url)
            return data
        }

        try await job.recordOnce()
        try await configService.save([], homes: [HomeLocation(home: "Zuhause", location: newLocation)])
        try await job.recordOnce()

        let fetched = await urls.all.map(\.absoluteString)
        #expect(fetched[0].contains("latitude=1.0&longitude=2.0"))
        #expect(fetched[1].contains("latitude=5.0&longitude=6.0"))
        #expect(await hours.keys == ["1.0,2.0", "5.0,6.0"])
    }

    @Test func theClockJobUsesTheNewLocationAfterTheDeploy() async throws {
        // Midnight sun: at 70N in June the sun never sets, at 0N it does; the location decides if an event is possible.
        let configService = service()
        let (stream, continuation) = AsyncStream<HomeInput>.makeStream()
        let sink = HomeEventSink(continuation: continuation, gauge: EventLoopGauge())
        let job = ClockJob(location: configService, homes: { ["Zuhause"] }, homeEventSink: sink)
        // The next sunrise at the new location, found minute by minute.
        let start = Date(timeIntervalSince1970: 1_794_614_400) // 2026-11-14T00:00Z
        let minutes = (0..<1440).map { start.addingTimeInterval(Double($0) * 60) }
        func sunrise(at location: Location) -> Date? {
            minutes.first { Sun.sunriseElevation(for: $0, latitude: location.latitude, longitude: location.longitude) == .horizon }
        }
        let newRise = try #require(sunrise(at: newLocation))
        #expect(sunrise(at: oldLocation) != newRise)

        try await configService.save([], homes: [HomeLocation(home: "Zuhause", location: newLocation)])
        try await job.run(JobRunContext(plannedAt: newRise, startedAt: Date(timeIntervalSince1970: 0)))
        continuation.finish()

        var sawSunrise = false
        for await input in stream {
            if case .event(.sunrise) = input { sawSunrise = true }
        }
        #expect(sawSunrise)
    }
}

private actor URLs {
    private(set) var all: [URL] = []
    func add(_ url: URL) { all.append(url) }
}

private actor Hours: WeatherHourStoring {
    private(set) var keys: [String] = []
    func upsert(_ hours: [WeatherHour]) async throws { keys.append(contentsOf: hours.map(\.locationKey)) }
}
