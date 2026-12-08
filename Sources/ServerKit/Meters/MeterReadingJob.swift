//
//  MeterReadingJob.swift
//  HomeAutomationServer
//

import Foundation
import HAModels
import Logging

/// Reads a cumulative meter from a ``MeterSource`` and reports it as a server-owned number (for a gas meter
/// `.gasMeterReading` on the home) with the origin `.job(name)`.
///
/// A run fails, and so counts for the scheduler's failure alert, when
/// - the device reports an error (`errorText` other than `no error`): logged with the device's text and its raw value,
/// - the value is not purely numeric (a dial it could not read is `N`),
/// - the value is lower than the last stored one, or
/// - the rate since the last stored reading exceeds `maxRatePerHour`.
///
/// What is plausible is decided against the last value the server stored, not the device's own `pre` value, and the
/// reading carries the server's time: the device sends 1970 dates after a reboot. A failed run reports nothing.
public struct MeterReadingJob: ScheduledJob {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case deviceError(String)
        case notNumeric(String)
        case decreased(value: Double, last: Double)
        case rateTooHigh(ratePerHour: Double, maxRatePerHour: Double)
        case unknownKey

        public var description: String {
            switch self {
            case .deviceError(let text): "The meter device reports an error: \(text)"
            case .notNumeric(let value): "The reading is not numeric: \(value)"
            case .decreased(let value, let last): "The reading \(value) is below the last stored \(last)"
            case .rateTooHigh(let rate, let max): "The rate \(rate) per hour is above the maximum \(max)"
            case .unknownKey: "The directory does not know the home of the meter yet"
            }
        }
    }

    /// The last stored reading and when it was stored.
    typealias LastReading = (value: Double, date: Date)

    public let name: String
    public let cadence: Duration
    public let runsAtStart = true
    public let failureAlertThreshold: Int?
    public let maxRatePerHour: Double

    private let key: @Sendable () async -> PropertyKey?
    private let source: any MeterSource
    private let lastReading: @Sendable (PropertyKey) async -> LastReading?
    private let report: @Sendable (PropertyKey, Value, Origin) async throws -> Bool
    private let now: @Sendable () -> Date
    private let logger: Logger

    /// - Parameters:
    ///   - key: The property the reading is stored on, `nil` while the directory does not know it.
    ///   - maxRatePerHour: The largest plausible consumption in the unit of the meter per hour.
    public init(name: String,
                key: @escaping @Sendable () async -> PropertyKey?,
                source: any MeterSource,
                maxRatePerHour: Double,
                cadence: Duration,
                failureAlertThreshold: Int?,
                homeManager: any HomeManagable,
                logger: Logger) {
        self.init(name: name, key: key, source: source, maxRatePerHour: maxRatePerHour, cadence: cadence,
                  failureAlertThreshold: failureAlertThreshold,
                  lastReading: { key in
                      await homeManager.states(of: key.type).first { $0.key == key }.flatMap { item in
                          guard case .number(let value)? = item.value else { return nil }
                          return (value, max(item.timestamp, item.lastReport ?? .distantPast))
                      }
                  },
                  report: { try await homeManager.report($0, value: $1, origin: $2) },
                  now: { Date() },
                  logger: logger)
    }

    init(name: String,
         key: @escaping @Sendable () async -> PropertyKey?,
         source: any MeterSource,
         maxRatePerHour: Double,
         cadence: Duration,
         failureAlertThreshold: Int?,
         lastReading: @escaping @Sendable (PropertyKey) async -> LastReading?,
         report: @escaping @Sendable (PropertyKey, Value, Origin) async throws -> Bool,
         now: @escaping @Sendable () -> Date,
         logger: Logger) {
        self.name = name
        self.key = key
        self.source = source
        self.maxRatePerHour = maxRatePerHour
        self.cadence = cadence
        self.failureAlertThreshold = failureAlertThreshold
        self.lastReading = lastReading
        self.report = report
        self.now = now
        self.logger = logger
    }

    public func run(plannedAt: Date) async throws {
        let sample = try await source.read()
        if let errorText = sample.errorText, !errorText.isEmpty, errorText != "no error" {
            logger.warning("The meter device reports an error", metadata: ["job": "\(name)", "error": "\(errorText)", "raw": "\(sample.value)"])
            throw Failure.deviceError(errorText)
        }
        guard Self.isNumeric(sample.value), let value = Double(sample.value) else {
            logger.warning("The meter reading is not numeric", metadata: ["job": "\(name)", "raw": "\(sample.value)"])
            throw Failure.notNumeric(sample.value)
        }
        guard let key = await key() else { throw Failure.unknownKey }
        let date = now()
        if let last = await lastReading(key) {
            guard value >= last.value else {
                logger.warning("The meter reading is below the last stored one",
                               metadata: ["job": "\(name)", "value": "\(value)", "last": "\(last.value)"])
                throw Failure.decreased(value: value, last: last.value)
            }
            // A reading in the same instant has no rate; the floor of one minute keeps a rerun from dividing by almost zero.
            let hours = max(date.timeIntervalSince(last.date), 60) / 3600
            let rate = (value - last.value) / hours
            guard rate <= maxRatePerHour else {
                logger.warning("The meter rate is above the maximum",
                               metadata: ["job": "\(name)", "value": "\(value)", "last": "\(last.value)",
                                          "ratePerHour": "\(rate)", "maxRatePerHour": "\(maxRatePerHour)"])
                throw Failure.rateTooHigh(ratePerHour: rate, maxRatePerHour: maxRatePerHour)
            }
        }
        _ = try await report(key, .number(value), .job(name))
    }

    /// Digits with at most one decimal point: no sign, no exponent, no unread dial (`N`).
    static func isNumeric(_ text: String) -> Bool {
        guard !text.isEmpty, text.contains(where: \.isASCII), text.filter({ $0 == "." }).count <= 1 else { return false }
        return text.allSatisfy { $0.isASCII && ($0.isNumber || $0 == ".") } && text.contains { $0.isNumber }
    }
}
