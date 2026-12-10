//
//  OutdoorTemperatureJobTests.swift
//  HomeAutomation
//

import Foundation
@testable import HAModels
@testable import ServerKit
import Testing

struct OutdoorTemperatureJobTests {
    private let location = Location(latitude: 52.5, longitude: 13.4)
    private let response = Data(#"{"latitude":52.5,"hourly":{"time":["2026-11-14T11:00","2026-11-14T12:00"],"temperature_2m":[7.9,8.3],"cloud_cover":[100,null],"is_day":[1,1]}}"#.utf8)

    @Test func storesOneTypedRowPerHour() async throws {
        let store = InMemoryHours()
        var job = OutdoorTemperatureJob(location: location, hours: store, homes: { [testHome] })
        let data = response
        job.fetch = { _ in data }

        try await job.recordOnce(now: Date(timeIntervalSince1970: 100))

        let rows = await store.rows
        #expect(rows.count == 2)
        #expect(rows[0].locationKey == "52.5,13.4")
        #expect(rows[0].hour == Date(timeIntervalSince1970: 1_794_654_000)) // 2026-11-14T11:00Z
        #expect(rows[1].hour.timeIntervalSince(rows[0].hour) == 3600)
        #expect(rows[0].temperature2mC == 7.9)
        #expect(rows[0].cloudCoverPercent == 100)
        #expect(rows[1].cloudCoverPercent == nil)
        #expect(rows[0].isDay == true)
        #expect(rows[0].windSpeed10mKmh == nil) // not in the response
        #expect(rows[0].fetchedAt == Date(timeIntervalSince1970: 100))
    }

    @Test func reportsTheCurrentHoursTemperatureAsServerOwnedEntity() async throws {
        let reports = Reports()
        var job = OutdoorTemperatureJob(location: location,
                                        hours: InMemoryHours(),
                                        homes: { [testHome] },
                                        outdoorKey: { Self.outdoorKey(of: $0) },
                                        report: { await reports.add($0, $1, $2) })
        let data = response
        job.fetch = { _ in data }

        try await job.run(JobRunContext(plannedAt: Date(timeIntervalSince1970: 1_794_654_000 + 1800), startedAt: Date(timeIntervalSince1970: 0))) // 11:30Z

        let all = await reports.all
        #expect(all.count == 1)
        #expect(all[0].0 == testOutdoorTemperatureKey)
        // a value of the home: it hangs on the home, no room and no device
        #expect(all[0].0.owner.level == .home)
        #expect(all[0].1 == .number(7.9))
        #expect(all[0].2 == .job("OutdoorTemperatureJob"))
    }

    private static func outdoorKey(of home: HomeName) -> PropertyKey {
        PropertyKey(home: TestIDs.shared.homeID(home), type: .temperatureSensor)
    }

    /// Two homes with two locations: each home reports the temperature of its own location on its own key; each fetches the weather
    /// of its own location.
    @Test func reportsTheOutdoorTemperatureOfEveryHomeFromItsOwnLocation() async throws {
        let farm = Location(latitude: -33.9, longitude: 151.2)
        let service = HomeAutomationConfigService(homes: [HomeLocation(home: "Zuhause", location: location), HomeLocation(home: "Hof", location: farm)], persist: { _ in })
        let reports = Reports()
        let store = InMemoryHours()
        let fetched = Fetched()
        var job = OutdoorTemperatureJob(location: service,
                                        hours: store,
                                        homes: { ["Zuhause", "Hof"] },
                                        outdoorKey: { Self.outdoorKey(of: $0) },
                                        report: { await reports.add($0, $1, $2) })
        let home = Data(#"{"hourly":{"time":["2026-11-14T11:00"],"temperature_2m":[7.9]}}"#.utf8)
        let hof = Data(#"{"hourly":{"time":["2026-11-14T11:00"],"temperature_2m":[24.5]}}"#.utf8)
        job.fetch = { url in
            await fetched.add(url)
            return url.absoluteString.contains("latitude=-33.9") ? hof : home
        }

        try await job.run(JobRunContext(plannedAt: Date(timeIntervalSince1970: 1_794_654_000 + 1800), startedAt: Date(timeIntervalSince1970: 0)))

        let all = await reports.all
        #expect(all.count == 2)
        #expect(all.first { $0.0 == Self.outdoorKey(of: "Zuhause") }?.1 == .number(7.9))
        #expect(all.first { $0.0 == Self.outdoorKey(of: "Hof") }?.1 == .number(24.5))
        #expect(all.allSatisfy { $0.0.owner.level == .home && $0.0.type == .temperatureSensor })
        #expect(Self.outdoorKey(of: "Zuhause") != Self.outdoorKey(of: "Hof"))
        // the weather rows are stored per location
        #expect(Set(await store.rows.map(\.locationKey)) == ["52.5,13.4", "-33.9,151.2"])
        #expect(await fetched.urls.count == 2)
    }

    @Test func homesAtOneLocationShareTheWeatherButReportEach() async throws {
        let reports = Reports()
        let fetched = Fetched()
        var job = OutdoorTemperatureJob(location: location,
                                        hours: InMemoryHours(),
                                        homes: { ["Zuhause", "Hof"] },
                                        outdoorKey: { Self.outdoorKey(of: $0) },
                                        report: { await reports.add($0, $1, $2) })
        let data = response
        job.fetch = { url in
            await fetched.add(url)
            return data
        }

        try await job.run(JobRunContext(plannedAt: Date(timeIntervalSince1970: 1_794_654_000 + 1800), startedAt: Date(timeIntervalSince1970: 0)))

        #expect(await fetched.urls.count == 1)
        #expect(await reports.all.count == 2)
    }

    @Test func aHomeTheDirectoryDoesNotKnowReportsNothing() async throws {
        let reports = Reports()
        var job = OutdoorTemperatureJob(location: location,
                                        hours: InMemoryHours(),
                                        homes: { [testHome] },
                                        outdoorKey: { _ in nil },
                                        report: { await reports.add($0, $1, $2) })
        let data = response
        job.fetch = { _ in data }

        try await job.run(JobRunContext(plannedAt: Date(timeIntervalSince1970: 1_794_654_000 + 1800), startedAt: Date(timeIntervalSince1970: 0)))

        #expect(await reports.all.isEmpty)
    }

    @Test func rejectsResponseWithoutHourlyBlock() async {
        let store = InMemoryHours()
        var job = OutdoorTemperatureJob(location: location, hours: store, homes: { [testHome] })
        job.fetch = { _ in Data(#"{"reason":"rate limit"}"#.utf8) }

        await #expect(throws: (any Error).self) { try await job.recordOnce() }
        #expect(await store.rows.isEmpty)
    }

    @Test func urlRequestsAllHourlyVariablesWithPastAndForecastDays() throws {
        let query = try OutdoorTemperatureJob.url(for: location).absoluteString
        for variable in ["temperature_2m", "apparent_temperature", "relative_humidity_2m", "dew_point_2m", "precipitation", "cloud_cover", "wind_speed_10m", "wind_direction_10m", "shortwave_radiation", "direct_radiation", "diffuse_radiation", "direct_normal_irradiance", "sunshine_duration", "is_day"] {
            #expect(query.contains(variable))
        }
        #expect(query.contains("latitude=52.5&longitude=13.4"))
        #expect(query.contains("past_days=1"))
        #expect(query.contains("forecast_days=2"))
        #expect(query.contains("timezone=UTC"))
    }

    @Test func historyItemExposesHeatingFields() {
        func id(_ type: CharacteristicsType) -> PropertyKey {
            testKey(placeId: "Kitchen", name: "Thermo", characteristic: type)
        }
        #expect(EntityHistoryItem(EntityStorageItem(key: id(.targetTemperature), targetTemperatureInC: 20.5)).targetTemperatureInC == 20.5)
        #expect(EntityHistoryItem(EntityStorageItem(key: id(.heatingMode), heatingMode: .heat)).heatingMode == .heat)
        #expect(EntityHistoryItem(EntityStorageItem(key: id(.valvePosition), valvePositionPercent: 35)).valvePositionPercent == 35)
    }

    @Test(arguments: HeatingMode.allCases)
    func heatingModeKeepsHAPRawValueAndApiValue(_ mode: HeatingMode) {
        #expect(HeatingMode(name: mode.name) == mode)
        let id = testKey(placeId: "Kitchen", name: "Thermo", characteristic: .heatingMode)
        let api = Components.Schemas.HistoryEntry(EntityStorageItem(key: id, heatingMode: mode))
        #expect(api.n == Double(mode.rawValue))
        #expect(HeatingMode(rawValue: 4) == nil)
        #expect([HeatingMode.off, .heat, .cool, .auto].map(\.rawValue) == [0, 1, 2, 3])
    }

    @Test func historyItemExposesTemperatureCalibration() {
        let id = testKey(placeId: "Kitchen", name: "Thermo", characteristic: .temperatureCalibration)
        let item = EntityStorageItem(key: id, temperatureCalibrationInC: -0.5)
        #expect(EntityHistoryItem(item).temperatureCalibrationInC == -0.5)
        #expect(Components.Schemas.HistoryEntry(item).n == -0.5)
    }
}

private actor Fetched {
    private(set) var urls: [URL] = []
    func add(_ url: URL) { urls.append(url) }
}

private actor InMemoryHours: WeatherHourStoring {
    private(set) var rows: [WeatherHour] = []
    func upsert(_ hours: [WeatherHour]) async throws {
        rows.append(contentsOf: hours)
    }
}

actor Reports {
    private(set) var all: [(PropertyKey, Value, Origin)] = []
    func add(_ id: PropertyKey, _ value: Value, _ origin: Origin) -> Bool {
        all.append((id, value, origin))
        return true
    }
}
