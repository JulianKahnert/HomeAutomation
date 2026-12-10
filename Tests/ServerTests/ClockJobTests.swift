//
//  ClockJobTests.swift
//  HomeAutomation
//

import Foundation
import HAApplicationLayer
@testable import HAModels
@testable import ServerKit
import Testing

/// The sun events come per home, from the location of that home.
struct ClockJobTests {
    private let berlin = Location(latitude: 52.52, longitude: 13.405)
    private let sydney = Location(latitude: -33.87, longitude: 151.21)
    private let day = Date(timeIntervalSince1970: 1_794_614_400) // 2026-11-14T00:00Z

    private func service() -> HomeAutomationConfigService {
        HomeAutomationConfigService(homes: [HomeLocation(home: "Zuhause", location: berlin), HomeLocation(home: "Wohnung", location: sydney)], persist: { _ in })
    }

    /// The events of one run of the job at `date`.
    private func events(at date: Date, homes: [HomeName] = ["Zuhause", "Wohnung"]) async throws -> [HomeEvent] {
        let (stream, continuation) = AsyncStream<HomeInput>.makeStream()
        let job = ClockJob(location: service(), homes: { homes }, homeEventSink: HomeEventSink(continuation: continuation, gauge: EventLoopGauge()))
        try await job.run(JobRunContext(plannedAt: date, startedAt: Date(timeIntervalSince1970: 0)))
        continuation.finish()
        var events: [HomeEvent] = []
        for await input in stream {
            if case .event(let event) = input { events.append(event) }
        }
        return events
    }

    private func sunrise(at location: Location) -> Date? {
        (0..<1440).map { day.addingTimeInterval(Double($0) * 60) }
            .first { Sun.sunriseElevation(for: $0, latitude: location.latitude, longitude: location.longitude) == .horizon }
    }

    private func sunset(at location: Location) -> Date? {
        (0..<1440).map { day.addingTimeInterval(Double($0) * 60) }
            .first { Sun.sunsetElevation(for: $0, latitude: location.latitude, longitude: location.longitude) == .horizon }
    }

    @Test func theSunriseOfAHomeCarriesTheHomeAndNotTheOthers() async throws {
        let berlinRise = try #require(sunrise(at: berlin))
        let sydneyRise = try #require(sunrise(at: sydney))
        #expect(berlinRise != sydneyRise)

        let atBerlin = try await events(at: berlinRise)
        let atSydney = try await events(at: sydneyRise)

        #expect(atBerlin.contains(.sunrise("Zuhause")))
        #expect(!atBerlin.contains(.sunrise("Wohnung")))
        #expect(atSydney.contains(.sunrise("Wohnung")))
        #expect(!atSydney.contains(.sunrise("Zuhause")))
    }

    @Test func theSunsetOfAHomeCarriesTheHomeAndNotTheOthers() async throws {
        let berlinSet = try #require(sunset(at: berlin))
        let sydneySet = try #require(sunset(at: sydney))
        #expect(berlinSet != sydneySet)

        let atBerlin = try await events(at: berlinSet)
        let atSydney = try await events(at: sydneySet)

        #expect(atBerlin.contains(.sunset("Zuhause")))
        #expect(!atBerlin.contains(.sunset("Wohnung")))
        #expect(atSydney.contains(.sunset("Wohnung")))
        #expect(!atSydney.contains(.sunset("Zuhause")))
    }

    @Test func theMinuteEventComesOnceNoMatterHowManyHomes() async throws {
        let date = day.addingTimeInterval(3 * 3600)

        let all = try await events(at: date)

        #expect(all.filter { if case .time = $0 { true } else { false } }.count == 1)
    }

    @Test func withoutKnownHomesThereIsNoSunEvent() async throws {
        let rise = try #require(sunrise(at: berlin))

        let all = try await events(at: rise, homes: [])

        #expect(all.allSatisfy { if case .time = $0 { true } else { false } })
    }
}

struct WarnedHomesTests {
    @Test func aHomeIsWarnedAboutOnce() async {
        let warned = WarnedHomes()
        #expect(await warned.isFirstWarning(for: "Buschstr. 18a"))
        #expect(await !warned.isFirstWarning(for: "Buschstr. 18a"))
        #expect(await warned.isFirstWarning(for: "Zuhause"))
    }
}
