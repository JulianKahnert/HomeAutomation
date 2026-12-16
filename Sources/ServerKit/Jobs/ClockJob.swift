//
//  ClockJob.swift
//  HomeAutomationServer
//
//  Created by Julian Kahnert on 16.02.25.
//

import Foundation
import HAModels
import Shared

/// The clock events (`time`, `sunrise`, `sunset`) on every full minute, from the scheduler's one minute grid. The sun
/// events come per home, from the location of that home.
struct ClockJob: ScheduledJob, Log {
    let name = "ClockJob"
    let displayName = "Uhrzeit-Takt"
    let cadence: Duration = .minutes(1)
    let location: any LocationProviding
    /// The homes of the directory; empty while it is not known yet (then there is no sun event).
    let homes: @Sendable () async -> [HomeName]
    let homeEventSink: HomeEventSink
    private let warnedHomes = WarnedHomes()

    func run(_ context: JobRunContext) async throws -> JobOutcome {
        let date = context.plannedAt
        // trigger stream event
        homeEventSink.yield(.time(date: date))

        // trigger sunset/sunrise event
        for home in await homes() {
            guard let location = await self.location.location(of: home) else {
                if await warnedHomes.isFirstWarning(for: home) {
                    log.warning("No sun events for a home without a location in the config", metadata: ["home": "\(home)"])
                }
                continue
            }
            if Sun.sunriseElevation(for: date, latitude: location.latitude, longitude: location.longitude) == .horizon {
                homeEventSink.yield(.sunrise(home))
            } else if Sun.sunsetElevation(for: date, latitude: location.latitude, longitude: location.longitude) == .horizon {
                homeEventSink.yield(.sunset(home))
            }
        }
        return .succeeded
    }
}
