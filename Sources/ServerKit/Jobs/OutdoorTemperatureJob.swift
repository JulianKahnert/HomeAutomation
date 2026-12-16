//
//  OutdoorTemperatureJob.swift
//  HomeAutomationServer
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HAModels
import Logging
import Shared

/// Stores the Open-Meteo weather of the configured location once an hour as one `weatherHours` row
/// per hour, so heating data can be compared with the weather, and reports the current hour's temperature
/// as the outdoor temperature of the home (a `.temperatureSensor` on the home) with the origin of this job. It runs per
/// home: each home has the location the configuration names at it (a home without one is skipped), and homes of one
/// location share the weather rows.
struct OutdoorTemperatureJob: ScheduledJob, Log {
    let location: any LocationProviding
    let hours: any WeatherHourStoring
    private let warnedHomes = WarnedHomes()
    /// The homes of the directory; with none nothing is fetched.
    var homes: @Sendable () async -> [HomeName] = { [] }
    /// The outdoor temperature property of a home (`HomeManagable.outdoorTemperatureKey(of:)`); the window projection and
    /// automations read it from there.
    var outdoorKey: @Sendable (HomeName) async -> PropertyKey? = { _ in nil }
    /// Reports a value of a server-owned property (`HomeManagable.report`).
    var report: @Sendable (PropertyKey, Value, Origin) async throws -> Bool = { _, _, _ in true }
    var fetch: @Sendable (URL) async throws -> Data = { url in
        try await URLSession.shared.data(from: url).0
    }

    /// Hourly variables requested; tilted irradiance is computed later from the radiation components.
    static let hourlyVariables = [
        "temperature_2m", "apparent_temperature", "relative_humidity_2m", "dew_point_2m", "precipitation", "cloud_cover",
        "wind_speed_10m", "wind_direction_10m", "shortwave_radiation", "direct_radiation", "diffuse_radiation",
        "direct_normal_irradiance", "sunshine_duration", "is_day"
    ].joined(separator: ",")

    static func locationKey(for location: Location) -> String {
        "\(location.latitude),\(location.longitude)"
    }

    /// `past_days`/`forecast_days` let later fetches fill gaps and replace forecasts with newer values.
    static func url(for location: Location) throws -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.open-meteo.com"
        components.path = "/v1/forecast"
        components.queryItems = [
            URLQueryItem(name: "latitude", value: "\(location.latitude)"),
            URLQueryItem(name: "longitude", value: "\(location.longitude)"),
            URLQueryItem(name: "hourly", value: hourlyVariables),
            URLQueryItem(name: "past_days", value: "1"),
            URLQueryItem(name: "forecast_days", value: "2"),
            URLQueryItem(name: "timezone", value: "UTC")
        ]
        guard let url = components.url else {
            throw URLError(.badURL)
        }
        return url
    }

    /// Fetches the weather and upserts one row per hour; returns the stored hours.
    @discardableResult
    func recordOnce(now: Date = Date()) async throws -> [WeatherHour] {
        // Read per run: the weather follows a deploy with a new location; rows are keyed by location, so hours of the
        // old one are never mixed in.
        let homes = await homes()
        var stored: [WeatherHour] = []
        var byLocation: [String: [WeatherHour]] = [:]
        for home in homes {
            guard let location = await self.location.location(of: home) else {
                if await warnedHomes.isFirstWarning(for: home) {
                    log.warning("No outdoor temperature for a home without a location in the config", metadata: ["home": "\(home)"])
                }
                continue
            }
            let locationKey = Self.locationKey(for: location)
            let hours: [WeatherHour]
            if let known = byLocation[locationKey] {
                hours = known
            } else {
                hours = try await fetchAndStore(location, now: now)
                byLocation[locationKey] = hours
                stored += hours
            }
            if let current = Self.currentTemperature(in: hours, at: now), let key = await outdoorKey(home) {
                _ = try await report(key, .number(current), .job(name))
            }
        }
        return stored
    }

    private func fetchAndStore(_ location: Location, now: Date) async throws -> [WeatherHour] {
        let data = try await fetch(try Self.url(for: location))
        let hours = try Self.parse(data, locationKey: Self.locationKey(for: location), fetchedAt: now)
        try await self.hours.upsert(hours)
        return hours
    }

    /// The temperature of the latest hour that started at or before `date` and has a reading.
    static func currentTemperature(in hours: [WeatherHour], at date: Date) -> Double? {
        hours.filter { $0.hour <= date && $0.temperature2mC != nil }
            .max { $0.hour < $1.hour }?
            .temperature2mC
    }

    /// Throws for a response without hourly data, so an error page is never stored.
    static func parse(_ data: Data, locationKey: String, fetchedAt: Date) throws -> [WeatherHour] {
        let hourly = try JSONDecoder().decode(Response.self, from: data).hourly
        let formatter = ISO8601DateFormatter()
        return try hourly.time.enumerated().map { index, time in
            // `timezone=UTC` sends "2026-11-14T11:00" without seconds and zone.
            guard let hour = formatter.date(from: time + ":00Z") else {
                throw URLError(.cannotParseResponse)
            }
            func value(_ series: [Double?]?) -> Double? {
                guard let series, index < series.count else { return nil }
                return series[index]
            }
            return WeatherHour(locationKey: locationKey,
                               hour: hour,
                               fetchedAt: fetchedAt,
                               temperature2mC: value(hourly.temperature2m),
                               apparentTemperatureC: value(hourly.apparentTemperature),
                               relativeHumidity2mPercent: value(hourly.relativeHumidity2m).map { Int($0.rounded()) },
                               dewPoint2mC: value(hourly.dewPoint2m),
                               precipitationMm: value(hourly.precipitation),
                               cloudCoverPercent: value(hourly.cloudCover).map { Int($0.rounded()) },
                               windSpeed10mKmh: value(hourly.windSpeed10m),
                               windDirection10mDeg: value(hourly.windDirection10m).map { Int($0.rounded()) },
                               shortwaveRadiationWm2: value(hourly.shortwaveRadiation),
                               directRadiationWm2: value(hourly.directRadiation),
                               diffuseRadiationWm2: value(hourly.diffuseRadiation),
                               directNormalIrradianceWm2: value(hourly.directNormalIrradiance),
                               sunshineDurationS: value(hourly.sunshineDuration),
                               isDay: value(hourly.isDay).map { $0 != 0 })
        }
    }

    private struct Response: Decodable {
        let hourly: Hourly
    }

    private struct Hourly: Decodable {
        let time: [String]
        let temperature2m, apparentTemperature, relativeHumidity2m, dewPoint2m, precipitation, cloudCover: [Double?]?
        let windSpeed10m, windDirection10m, shortwaveRadiation, directRadiation, diffuseRadiation: [Double?]?
        let directNormalIrradiance, sunshineDuration, isDay: [Double?]?

        enum CodingKeys: String, CodingKey {
            case time
            case temperature2m = "temperature_2m", apparentTemperature = "apparent_temperature"
            case relativeHumidity2m = "relative_humidity_2m", dewPoint2m = "dew_point_2m", precipitation
            case cloudCover = "cloud_cover", windSpeed10m = "wind_speed_10m", windDirection10m = "wind_direction_10m"
            case shortwaveRadiation = "shortwave_radiation", directRadiation = "direct_radiation"
            case diffuseRadiation = "diffuse_radiation", directNormalIrradiance = "direct_normal_irradiance"
            case sunshineDuration = "sunshine_duration", isDay = "is_day"
        }
    }

    // MARK: ScheduledJob

    let name = "OutdoorTemperatureJob"
    let displayName = "Wetter"
    let cadence: Duration = .hours(1)
    let runsAtStart = true

    func run(_ context: JobRunContext) async throws -> JobOutcome {
        try await recordOnce(now: context.plannedAt)
        return .succeeded
    }
}
