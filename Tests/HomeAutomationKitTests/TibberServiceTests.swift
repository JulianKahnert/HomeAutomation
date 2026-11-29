//
//  TibberServiceTests.swift
//  HomeAutomation
//

import Foundation
@testable import HAImplementations
import Testing
import TibberSwift

struct TibberServiceTests {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    private static func response(startingAt start: Date) throws -> PriceInfoToday {
        let json = """
        {"homes":[{"id":"\(UUID().uuidString)","currentSubscription":{"priceInfo":{"today":[
        {"total":0.2,"energy":0.1,"tax":0.1,"startsAt":\(start.timeIntervalSinceReferenceDate),"currency":"EUR"}]}}}]}
        """
        return try JSONDecoder().decode(PriceInfoToday.self, from: Data(json.utf8))
    }

    @Test
    func repeatedPriceRequestsOnOneDayCallTibberOnce() async throws {
        let counter = Counter()
        let info = try Self.response(startingAt: Date())
        let service = TibberService(fetchToday: {
            counter.increment()
            return info
        })

        _ = try await service.getPricesToday()
        _ = try await service.getCheapestPricesToday(for: .hours(1))
        _ = try await service.getPricesToday()

        #expect(counter.count == 1)
    }
}
