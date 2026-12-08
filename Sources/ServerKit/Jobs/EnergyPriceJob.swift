//
//  EnergyPriceJob.swift
//  HomeAutomationServer
//

import Foundation
import HAModels
import Logging
import Shared

/// Reports the current electricity price as the property of every home (`.energyPrice` on the home) with the origin of this
/// job: the one tariff of the house holds for each of its homes.
/// A source that fails or knows no price for now fails the run, so `/health` shows the job's last success.
struct EnergyPriceJob: ScheduledJob, Log {
    struct NoPriceError: Error {}

    let name = "EnergyPriceJob"
    let cadence: Duration = .minutes(15)
    let runsAtStart = true

    /// The price in EUR per kWh that is valid at the given date, `nil` without one.
    let currentPrice: @Sendable (Date) async throws -> Double?
    /// The homes of the directory.
    let homes: @Sendable () async -> [HomeName]
    /// The property of the electricity price of a home; `nil` while the directory does not know the home.
    let priceKey: @Sendable (HomeName) async -> PropertyKey?
    /// Reports a value of a server-owned property (`HomeManagable.report`).
    let report: @Sendable (PropertyKey, Value, Origin) async throws -> Bool

    func run(plannedAt: Date) async throws {
        guard let price = try await currentPrice(plannedAt) else { throw NoPriceError() }
        for home in await homes() {
            guard let key = await priceKey(home) else { continue }
            _ = try await report(key, .number(price), .job(name))
        }
    }
}
