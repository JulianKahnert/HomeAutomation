//
//  PulseSource.swift
//  HomeAutomationServer
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What a pulse counting device reports at a moment.
public struct PulseSample: Sendable, Equatable {
    /// The pulses since the device booted; the count lives in RAM and starts at 0 on every boot.
    public let pulses: Int
    /// The seconds since the device booted.
    public let uptime: TimeInterval
    /// The WiFi signal in dBm; only logged.
    public let wifiSignal: Double?

    public init(pulses: Int, uptime: TimeInterval, wifiSignal: Double?) {
        self.pulses = pulses
        self.uptime = uptime
        self.wifiSignal = wifiSignal
    }
}

/// Where a ``PulseMeterJob`` gets its samples from.
public protocol PulseSource: Sendable {
    /// One sample of the device; throws when it cannot be reached or answers nonsense.
    func sample() async throws -> PulseSample
}

/// Reads an ESPHome pulse counter (ESP8266, Wemos D1 mini) over ESPHome's read-only REST web server.
///
/// One `GET <url>/sensor/<entity>` per entity, each answered with `{"id":"sensor-gas_pulses","value":4218,"state":"4218 pulses"}`;
/// only `value` is used. The entities are `gas_pulses` (pulses since boot), `uptime` (seconds) and `wifi_signal` (dBm,
/// optional: its failure does not fail the sample).
public struct ESPHomePulseSource: PulseSource {
    public struct ReadError: Error, Equatable, CustomStringConvertible {
        public let description: String
    }

    public let url: URL
    public let timeout: TimeInterval
    private let pulseEntity = "gas_pulses"
    private let uptimeEntity = "uptime"
    private let wifiEntity = "wifi_signal"

    public init(url: URL, timeout: TimeInterval = 10) {
        self.url = url
        self.timeout = timeout
    }

    /// The three URLs, in the order pulses, uptime, WiFi signal.
    var endpoints: [URL] {
        [pulseEntity, uptimeEntity, wifiEntity].map { url.appendingPathComponent("sensor/\($0)") }
    }

    public func sample() async throws -> PulseSample {
        async let pulses = fetch(endpoints[0])
        async let uptime = fetch(endpoints[1])
        let wifi = try? await fetch(endpoints[2])
        return try Self.sample(pulses: await pulses, uptime: await uptime, wifiSignal: wifi)
    }

    /// The sample of the three answers; `wifiSignal` may be missing or unreadable.
    static func sample(pulses: Data, uptime: Data, wifiSignal: Data?) throws -> PulseSample {
        let count = try value(of: pulses, entity: "gas_pulses")
        guard count >= 0, count.rounded() == count, count < Double(Int.max) else {
            throw ReadError(description: "The pulse count \(count) is not a whole number of at least 0")
        }
        let seconds = try value(of: uptime, entity: "uptime")
        guard seconds >= 0 else { throw ReadError(description: "The uptime \(seconds) is negative") }
        return PulseSample(pulses: Int(count), uptime: seconds, wifiSignal: wifiSignal.flatMap { try? value(of: $0, entity: "wifi_signal") })
    }

    private static func value(of data: Data, entity: String) throws -> Double {
        struct Answer: Decodable { let value: Double }
        do {
            let value = try JSONDecoder().decode(Answer.self, from: data).value
            guard value.isFinite else { throw ReadError(description: "The value of \(entity) is not finite") }
            return value
        } catch let error as ReadError {
            throw error
        } catch {
            throw ReadError(description: "The answer for \(entity) has no readable value: \(error)")
        }
    }

    private func fetch(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        let (data, response) = try await URLSession.shared.data(for: request)
        if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 {
            throw ReadError(description: "The pulse device answered HTTP \(status) for \(url.path)")
        }
        return data
    }
}
