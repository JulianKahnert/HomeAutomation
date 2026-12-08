//
//  EnergyPriceJobTests.swift
//  HomeAutomation
//

import Foundation
@testable import HAModels
@testable import ServerKit
import Shared
import Testing

struct EnergyPriceJobTests {
    private static func priceKey(of home: HomeName) -> PropertyKey {
        PropertyKey(home: TestIDs.shared.homeID(home), type: .energyPrice)
    }

    @Test func reportsTheCurrentPriceAsServerOwnedEntity() async throws {
        let reports = Reports()
        let job = EnergyPriceJob(currentPrice: { _ in 0.27 },
                                 homes: { [testHome] },
                                 priceKey: { Self.priceKey(of: $0) },
                                 report: { await reports.add($0, $1, $2) })

        try await job.run(plannedAt: Date(timeIntervalSince1970: 100))

        let all = await reports.all
        #expect(all.count == 1)
        #expect(all[0].0 == testElectricityPriceKey)
        #expect(all[0].0.owner.level == .home)
        #expect(all[0].1 == .number(0.27))
        #expect(all[0].2 == .job("EnergyPriceJob"))
    }

    @Test func theTariffOfTheHouseHoldsForEveryHome() async throws {
        let reports = Reports()
        let job = EnergyPriceJob(currentPrice: { _ in 0.31 },
                                 homes: { ["Zuhause", "Hof"] },
                                 priceKey: { Self.priceKey(of: $0) },
                                 report: { await reports.add($0, $1, $2) })

        try await job.run(plannedAt: Date(timeIntervalSince1970: 100))

        let all = await reports.all
        #expect(Set(all.map(\.0)) == [Self.priceKey(of: "Zuhause"), Self.priceKey(of: "Hof")])
        #expect(all.allSatisfy { $0.1 == .number(0.31) && $0.2 == .job("EnergyPriceJob") })
    }

    @Test func aHomeTheDirectoryDoesNotKnowIsSkipped() async throws {
        let reports = Reports()
        let job = EnergyPriceJob(currentPrice: { _ in 0.31 },
                                 homes: { ["Zuhause", "Hof"] },
                                 priceKey: { $0 == "Hof" ? Self.priceKey(of: $0) : nil },
                                 report: { await reports.add($0, $1, $2) })

        try await job.run(plannedAt: Date(timeIntervalSince1970: 100))

        #expect(await reports.all.map(\.0) == [Self.priceKey(of: "Hof")])
    }

    @Test func failingSourceThrowsAndReportsNothing() async {
        let reports = Reports()
        let job = EnergyPriceJob(currentPrice: { _ in throw URLError(.notConnectedToInternet) },
                                 homes: { [testHome] },
                                 priceKey: { Self.priceKey(of: $0) },
                                 report: { await reports.add($0, $1, $2) })

        await #expect(throws: (any Error).self) { try await job.run(plannedAt: Date()) }
        #expect(await reports.all.isEmpty)
    }

    @Test func noPriceForNowIsAFailure() async {
        let job = EnergyPriceJob(currentPrice: { _ in nil }, homes: { [testHome] }, priceKey: { Self.priceKey(of: $0) }, report: { _, _, _ in true })
        await #expect(throws: (any Error).self) { try await job.run(plannedAt: Date()) }
    }
}

struct DisturbancesTests {
    @Test func aFailureIsNewOnlyOncePerDisturbance() async {
        let disturbances = Disturbances<String>()
        #expect(await disturbances.began("job"))
        #expect(await !disturbances.began("job"))
        #expect(await disturbances.recovered("job"))
        #expect(await !disturbances.recovered("job"))
        #expect(await disturbances.began("job"))
    }
}
