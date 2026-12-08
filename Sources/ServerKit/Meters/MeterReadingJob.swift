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
/// The meter device judges plausibility itself, the server does not: it takes a reading the device reports without an
/// error and does not compare it with an earlier one. A run fails, and so counts for the job's degradation, when
/// - the device reports an error (`errorText` other than `no error`): logged as a warning with the device's text and its
///   raw value (`MeterSample/raw`), or
/// - the value is not purely numeric (a dial it could not read is `N`).
///
/// The reading carries the server's time, never the device's: it sends 1970 dates after a reboot. A failed run reports nothing.
public struct MeterReadingJob: ScheduledJob {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case deviceError(String)
        case notNumeric(String)
        case unknownKey

        public var description: String {
            switch self {
            case .deviceError(let text): "The meter device reports an error: \(text)"
            case .notNumeric(let value): "The reading is not numeric: \(value)"
            case .unknownKey: "The directory does not know the home of the meter yet"
            }
        }
    }

    public let name: String
    public let displayName: String
    public let cadence: Duration
    public let runsAtStart = true
    public let degradedAfterFailures: Int?

    private let key: @Sendable () async -> PropertyKey?
    private let source: any MeterSource
    private let report: @Sendable (PropertyKey, Value, Origin) async throws -> Bool
    private let logger: Logger

    /// - Parameters:
    ///   - key: The property the reading is stored on, `nil` while the directory does not know it.
    public init(name: String,
                displayName: String,
                key: @escaping @Sendable () async -> PropertyKey?,
                source: any MeterSource,
                cadence: Duration,
                degradedAfterFailures: Int?,
                homeManager: any HomeManagable,
                logger: Logger) {
        self.init(name: name, displayName: displayName, key: key, source: source, cadence: cadence,
                  degradedAfterFailures: degradedAfterFailures,
                  report: { try await homeManager.report($0, value: $1, origin: $2) },
                  logger: logger)
    }

    init(name: String,
         displayName: String,
         key: @escaping @Sendable () async -> PropertyKey?,
         source: any MeterSource,
         cadence: Duration,
         degradedAfterFailures: Int?,
         report: @escaping @Sendable (PropertyKey, Value, Origin) async throws -> Bool,
         logger: Logger) {
        self.name = name
        self.displayName = displayName
        self.key = key
        self.source = source
        self.cadence = cadence
        self.degradedAfterFailures = degradedAfterFailures
        self.report = report
        self.logger = logger
    }

    public func run(plannedAt: Date) async throws {
        let sample = try await source.read()
        if let errorText = sample.errorText, !errorText.isEmpty, errorText != "no error" {
            logger.warning("The meter device reports an error", metadata: ["job": "\(name)", "error": "\(errorText)", "raw": "\(sample.raw ?? sample.value)"])
            throw Failure.deviceError(errorText)
        }
        guard Self.isNumeric(sample.value), let value = Double(sample.value) else {
            logger.warning("The meter reading is not numeric", metadata: ["job": "\(name)", "raw": "\(sample.value)"])
            throw Failure.notNumeric(sample.value)
        }
        guard let key = await key() else { throw Failure.unknownKey }
        _ = try await report(key, .number(value), .job(name))
    }

    /// Digits with at most one decimal point: no sign, no exponent, no unread dial (`N`).
    static func isNumeric(_ text: String) -> Bool {
        guard !text.isEmpty, text.contains(where: \.isASCII), text.filter({ $0 == "." }).count <= 1 else { return false }
        return text.allSatisfy { $0.isASCII && ($0.isNumber || $0 == ".") } && text.contains { $0.isNumber }
    }
}
