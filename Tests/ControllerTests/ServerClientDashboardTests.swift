//
//  ServerClientDashboardTests.swift
//  ControllerTests
//

import Foundation
import HAModels
import HTTPTypes
import OpenAPIRuntime
@testable import ServerClient
import Synchronization
import Testing

/// The generic reads of the dashboard over data in memory: `GET /properties`, `GET /homes` and `POST /history/query` with
/// names, sampling, pages and the limits of the real server.
private final class DashboardServer: ClientTransport, Sendable {
    /// One property: its changes in any order and when it last reported (its newest change when `nil`).
    struct Series: Sendable {
        let key: PropertyKey
        var home: HomeID
        var changes: [(date: Date, value: Value)]
        var lastReport: Date?
    }

    struct HistoryRequest: Sendable {
        let keys: Int
        let sampleSeconds: Int?
    }

    let series: [Series]
    let homes: [HomeID: String]
    let pageSize: Int
    /// Answers this operation with 500.
    let failing: String?
    private let state = Mutex<(operations: [String], history: [HistoryRequest])>(([], []))

    init(_ series: [Series], homes: [HomeID: String], pageSize: Int = 5_000, failing: String? = nil) {
        self.series = series
        self.homes = homes
        self.pageSize = pageSize
        self.failing = failing
    }

    var operations: [String] { state.withLock { $0.operations } }
    var historyRequests: [HistoryRequest] { state.withLock { $0.history } }

    func send(_ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String) async throws -> (HTTPResponse, HTTPBody?) {
        state.withLock { $0.operations.append(operationID) }
        guard operationID != failing else { return (HTTPResponse(status: .internalServerError), nil) }
        let json: Any
        switch operationID {
        case "getProperties":
            json = series.map(info)
        case "getHomes":
            json = homes.map { ["id": $0.key.raw.uuidString, "name": "Haus", "timeZone": $0.value] }
        case "queryHistory":
            let data = try await Data(collecting: try #require(body), upTo: 10_000_000)
            json = try history(try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any]))
        default:
            return (HTTPResponse(status: .notFound), nil)
        }
        var response = HTTPResponse(status: .ok)
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(try JSONSerialization.data(withJSONObject: json)))
    }

    private static let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    private func ref(_ key: PropertyKey) -> [String: String] {
        var ref = ["level": key.owner.level.rawValue, "id": key.owner.rawID.uuidString, "characteristicType": key.type.rawValue]
        ref["name"] = key.name
        return ref
    }

    private func entry(_ change: (date: Date, value: Value)) -> [String: Any] {
        var entry: [String: Any] = ["t": change.date.formatted(Self.format)]
        switch change.value {
        case .number(let number): entry["n"] = number
        case .bool(let flag): entry["b"] = flag
        case .text(let text): entry["s"] = text
        }
        return entry
    }

    private func info(_ series: Series) -> [String: Any] {
        var info: [String: Any] = ["key": ref(series.key), "place": ["homeId": series.home.raw.uuidString, "homeName": "Haus"], "valueKind": series.key.type.rawValue]
        if let newest = series.changes.max(by: { $0.date < $1.date }) {
            info["current"] = entry(newest)
            info["lastReport"] = (series.lastReport ?? newest.date).formatted(Self.format)
        }
        return info
    }

    private func history(_ body: [String: Any]) throws -> [String: Any] {
        let keys = try #require(body["keys"] as? [[String: String]])
        let start = try Self.format.parse(try #require(body["start"] as? String))
        let end = try Self.format.parse(try #require(body["end"] as? String))
        guard (1...100).contains(keys.count) else { throw FakeServerError.tooManyKeys }
        guard end >= start, end.timeIntervalSince(start) <= FakeServer.maxRange else { throw FakeServerError.rangeTooLong }
        let sampleSeconds = body["sampleSeconds"] as? Int
        state.withLock { $0.history.append(HistoryRequest(keys: keys.count, sampleSeconds: sampleSeconds)) }
        let cursors = body["cursors"] as? [[String: Any]] ?? []
        return ["results": keys.map { key -> [String: Any] in
            guard let found = series.first(where: { ref($0.key) == key }) else { return ["key": key, "status": "unknownKey", "entries": [Any]()] }
            let newestFirst = found.changes.sorted { $0.date > $1.date }
            var inRange = newestFirst.filter { $0.date >= start && $0.date < end }
            if let sampleSeconds {
                var seen: Set<Int> = []
                inRange = inRange.filter { seen.insert(Int($0.date.timeIntervalSince1970) / sampleSeconds).inserted }
            }
            let skip = cursors.first { $0["key"] as? [String: String] == key }.flatMap { $0["cursor"] as? String }.flatMap(Int.init) ?? 0
            let page = inRange.dropFirst(skip).prefix(pageSize)
            let isLast = skip + page.count >= inRange.count
            var result: [String: Any] = ["key": key, "status": isLast ? "ok" : "truncated", "entries": page.map(entry)]
            if !isLast { result["nextCursor"] = String(skip + page.count) }
            if isLast, let previous = newestFirst.first(where: { $0.date < start }) { result["previous"] = entry(previous) }
            if skip == 0, let newest = newestFirst.first { result["lastReport"] = (found.lastReport ?? newest.date).formatted(Self.format) }
            return result
        }]
    }
}

@Suite("The energy dashboard built in the app over the generic endpoints")
struct ServerClientDashboardTests {
    private let home = HomeID(UUID())
    private let room = RoomID(UUID())
    /// 15:00 in Berlin on a Monday.
    private let now = Date(timeIntervalSince1970: 1_797_861_600)

    private var berlin: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt
        return calendar
    }

    private var midnight: Date { berlin.startOfDay(for: now) }

    private func hoursAgo(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3_600) }

    private func series(_ type: CharacteristicsType, named name: String? = nil, _ changes: [(date: Date, value: Value)], lastReport: Date? = nil, inRoom: Bool = false) -> DashboardServer.Series {
        let owner: PropertyOwner
        if inRoom { owner = .room(room) } else { owner = .home(home) }
        return .init(key: PropertyKey(owner: owner, type: type, name: name), home: home, changes: changes, lastReport: lastReport)
    }

    /// A reading every hour since `days` days, rising by `perHour`; the last one was an hour ago.
    private func meter(days: Int, perHour: Double, from base: Double = 1_000) -> [(date: Date, value: Value)] {
        (0..<(days * 24)).map { (hoursAgo(Double(days * 24 - $0)), .number(base + Double($0) * perHour)) }
    }

    private func dashboard(_ server: DashboardServer) async throws -> EnergyDashboard {
        let now = now
        return try await ServerClient(url: URL(string: "http://localhost:8080").unwrapped, transport: server).getEnergyDashboard(now: { now })
    }

    private func close(_ value: Double?, _ expected: Double) -> Bool { value.map { abs($0 - expected) < 1e-6 } ?? false }

    @Test("months over two years are complete across the requests they are read in, sampled and paged", arguments: [5_000, 100])
    func monthsAcrossTheSeams(pageSize: Int) async throws {
        let server = DashboardServer([series(.electricityImportReading, meter(days: 600, perHour: 0.5))], homes: [home: "Europe/Berlin"], pageSize: pageSize)

        let dashboard = try await dashboard(server)

        let months = dashboard.electricityMonths
        #expect(months.count == 24)
        #expect(months.first?.start == berlin.date(from: DateComponents(year: 2025, month: 1, day: 1)))
        #expect(months[0].amount == nil, "the meter reports since the end of April 2025")
        for month in months where month.amount != nil && !month.isPartial {
            let hours = (berlin.dateInterval(of: .month, for: month.start)?.duration ?? 0) / 3_600
            #expect(close(month.amount, hours * 0.5), "\(month.start)")
        }
        // From the sample of the first six hours (the reading at 17:00 UTC, three after the first) to the reading an hour ago: 14 396 hours.
        let total: Double = months.compactMap(\.amount).reduce(0, +)
        #expect(close(total, 7_198), "nothing is lost at a seam: \(total)")
        #expect(months.map(\.isPartial).filter { $0 }.count == 2, "the first and the running month")
        #expect(months.last?.isPartial == true)
        #expect(server.historyRequests.filter { $0.sampleSeconds == nil }.count == (pageSize == 100 ? 2 : 1))
        if pageSize == 5_000 {
            #expect(server.operations.sorted() == ["getHomes", "getProperties", "queryHistory", "queryHistory", "queryHistory"])
        }
    }

    @Test("the days end with today, which costs what its stretches cost at their prices")
    func daysAndCost() async throws {
        let prices: [(date: Date, value: Value)] = [(midnight.addingTimeInterval(-7_200), .number(0.2)), (midnight.addingTimeInterval(10 * 3_600), .number(0.4))]
        let dashboard = try await dashboard(DashboardServer([
            series(.electricityImportReading, meter(days: 30, perHour: 0.5)),
            series(.energyPrice, prices, lastReport: now)
        ], homes: [home: "Europe/Berlin"]))

        #expect(dashboard.electricityDays.count == 7)
        #expect(dashboard.electricityDays.last?.start == midnight)
        #expect(dashboard.electricityDays.dropLast().allSatisfy { close($0.amount, 12) && !$0.isPartial })
        #expect(dashboard.electricityDays.last?.isPartial == true)
        #expect(close(dashboard.electricityToday, 7))
        #expect(dashboard.currentPrice == 0.4)
        #expect(close(dashboard.costToday, 5 * 0.2 + 2 * 0.4))
        #expect(dashboard.timeZone.identifier == "Europe/Berlin")
    }

    @Test("a price nobody reports any more is neither the current one nor does it price the day")
    func silentPrice() async throws {
        let dashboard = try await dashboard(DashboardServer([
            series(.electricityImportReading, meter(days: 2, perHour: 0.5)),
            series(.energyPrice, [(hoursAgo(30), .number(0.2))], lastReport: hoursAgo(2))
        ], homes: [home: "Europe/Berlin"]))

        #expect(dashboard.currentPrice == nil)
        #expect(dashboard.costToday == nil)
        #expect(close(dashboard.electricityToday, 7))
    }

    @Test("a meter that stands still measures 0 as long as it reports, and a replaced one does not count backwards")
    func standingAndReplacedMeter() async throws {
        let gas: [(date: Date, value: Value)] = [(hoursAgo(24 * 40), .number(41_700)), (hoursAgo(24 * 15), .number(41_736)), (hoursAgo(24 * 14), .number(11))]
        let dashboard = try await dashboard(DashboardServer([
            series(.gasMeterReading, gas, lastReport: now),
            series(.electricityImportReading, [(hoursAgo(48), .number(100)), (hoursAgo(47), .number(101))], lastReport: now)
        ], homes: [home: "Europe/Berlin"]))

        #expect(close(dashboard.gasMonths.compactMap(\.amount).reduce(0, +), 36))
        #expect(dashboard.electricityToday == 0)
    }

    @Test("the unnamed meter wins over named ones; without it the first by name", arguments: [true, false])
    func choosesTheMeter(hasUnnamed: Bool) async throws {
        var all = [
            series(.electricityImportReading, named: "Stromzähler (Gateway)", meter(days: 2, perHour: 3)),
            series(.electricityImportReading, named: "Alter Zähler", meter(days: 2, perHour: 2))
        ]
        if hasUnnamed { all.append(series(.electricityImportReading, meter(days: 2, perHour: 1))) }

        let dashboard = try await dashboard(DashboardServer(all, homes: [home: "Europe/Berlin"]))

        #expect(close(dashboard.electricityToday, hasUnnamed ? 14 : 28))
    }

    @Test("the outdoor temperature is the heat pump's, the cloud's while that is silent; the rest of the named temperatures is the heat pump's")
    func temperatures() async throws {
        func server(heatPumpReport: Date) -> DashboardServer {
            DashboardServer([
                series(.waterPressure, [(hoursAgo(100), .number(1.6))], lastReport: hoursAgo(0.1)),
                series(.hotWaterTemperature, [(hoursAgo(1), .number(48))]),
                series(.genericTemperature, named: "Außentemperatur Cloud", [(hoursAgo(1), .number(3))], inRoom: true),
                series(.genericTemperature, named: "Außentemperatur Wärmepumpe", [(hoursAgo(20), .number(2))], lastReport: heatPumpReport, inRoom: true),
                series(.genericTemperature, named: "Heizkreis Vorlauf", [(hoursAgo(1), .number(38))], inRoom: true),
                series(.genericTemperature, named: "Heizkreis Rücklauf", [(hoursAgo(1), .number(31))], inRoom: true)
            ], homes: [home: "Europe/Berlin"])
        }

        let fresh = try await dashboard(server(heatPumpReport: hoursAgo(2.9)))
        let silent = try await dashboard(server(heatPumpReport: hoursAgo(3.1)))

        #expect(fresh.outdoorTemperature == 2)
        #expect(silent.outdoorTemperature == 3)
        #expect(fresh.heatPump.map(\.name) == ["Heizkreis Rücklauf", "Heizkreis Vorlauf", nil, nil])
        #expect(fresh.heatPump.map(\.value) == [31, 38, 48, 1.6])
        #expect(fresh.heatPump.last?.timestamp == hoursAgo(0.1), "an unchanged value is as fresh as its last report")
        #expect(fresh.electricityMonths.isEmpty && fresh.electricityDays.isEmpty)
    }

    @Test("the car and the solar panels: state, running charge, energy since midnight")
    func carAndSolar() async throws {
        let dashboard = try await dashboard(DashboardServer([
            series(.genericState, named: EnergyMeasuringPoint.carCharging, [
                (hoursAgo(24 * 9), .text("charging")), (hoursAgo(24 * 5), .text("disconnected")), (hoursAgo(2), .text("charging"))
            ]),
            series(.genericState, named: "Betriebsart", [(hoursAgo(1), .text("connected"))]),
            series(.energyDelivered, named: EnergyMeasuringPoint.carCharging, [(midnight.addingTimeInterval(-900), .number(100)), (midnight, .number(1)), (hoursAgo(1), .number(2.5))]),
            series(.energyDelivered, named: EnergyMeasuringPoint.solarProduction, [(hoursAgo(24), .number(0))], lastReport: now)
        ], homes: [home: "Europe/Berlin"]))

        let car = try #require(dashboard.car)
        #expect(car.state == .charging)
        #expect(car.since == hoursAgo(2))
        #expect(car.energyToday == 3.5)
        #expect(car.charges == [
            DateInterval(start: midnight.addingTimeInterval(-6 * 86_400), end: hoursAgo(24 * 5)),
            DateInterval(start: hoursAgo(2), end: now)
        ])
        #expect(dashboard.solarToday == 0, "the server stores no repeated zero, but the report of today counts")
    }

    @Test("a server without any of the properties gives an empty dashboard and no history request")
    func emptyServer() async throws {
        let server = DashboardServer([], homes: [:])

        let dashboard = try await dashboard(server)

        #expect(dashboard == EnergyDashboard())
        #expect(server.historyRequests.isEmpty)
    }

    @Test("the periods follow the clock of the home that owns the meters")
    func timeZoneOfTheHome() async throws {
        let other = HomeID(UUID())
        var elsewhere = series(.genericTemperature, named: "Heizkreis", [(hoursAgo(1), .number(20))])
        elsewhere.home = other
        let server = DashboardServer([elsewhere, series(.gasMeterReading, meter(days: 3, perHour: 1))], homes: [home: "America/New_York", other: "Asia/Tokyo"])

        let dashboard = try await dashboard(server)

        var newYork = Calendar(identifier: .gregorian)
        newYork.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        #expect(dashboard.timeZone == newYork.timeZone)
        #expect(dashboard.gasMonths.last?.start == newYork.dateInterval(of: .month, for: now)?.start)
        #expect(dashboard.heatPump.isEmpty, "what stands in another home is not shown")
    }

    @Test("a failed request throws instead of an empty dashboard", arguments: ["getProperties", "getHomes", "queryHistory"])
    func failedRequestThrows(operation: String) async {
        let server = DashboardServer([series(.gasMeterReading, meter(days: 3, perHour: 1))], homes: [home: "Europe/Berlin"], failing: operation)
        await #expect(throws: (any Error).self) { _ = try await dashboard(server) }
    }
}
