//
//  MeterSource.swift
//  HomeAutomationServer
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One reading of a meter device: what it read from the dials at a moment.
public struct MeterReading: Sendable, Equatable {
    /// When the device took the reading, by the device's clock: after a reboot it says 1970 until it knows the time, so a
    /// reader checks it against its own clock.
    public let timestamp: Date
    /// The reading as text, as the device read it from the dials (`44313.321`); the digits it could not read are `N`.
    /// The device's own verdict on it (its plausibility check, its error text) is not part of it.
    public let raw: String

    public init(timestamp: Date, raw: String) {
        self.timestamp = timestamp
        self.raw = raw
    }
}

/// Where a ``MeterReadingJob`` gets its readings from.
public protocol MeterSource: Sendable {
    /// The device's log: one reading per device round with the device's own timestamp, in any order. Big and slow (about
    /// 30 KB, around 9 s for the camera). `since` is the oldest moment the caller cares about, `now` the server's time: a
    /// source with a log per day reads the day before only when `since` lies on it.
    func log(since: Date, now: Date) async throws -> [MeterReading]
    /// The raw value of the device's latest round, as text (`44313.321`, unread digits `N`). Tiny and quick; the fallback
    /// when ``log(since:now:)`` fails.
    func currentRaw() async throws -> String
}

/// Reads the meter camera of the AI-on-the-edge-device firmware (ESP32-CAM) over HTTP.
///
/// - ``log(since:now:)``: `GET <url>/data`, the log of today (CSV, one line per round, about every 5 minutes, about 30 KB):
///   `timestamp,numberName,rawValue,value,preValue,rate,changeAbsolute,errorText,digit confidences…`, plus, only when `since`
///   lies before midnight of today in `timeZone`, yesterday's file `GET <url>/fileserver/log/data/data_YYYY-MM-DD.csv`
///   (optional, a failure to get it is ignored). Both with a 90 s timeout.
/// - ``currentRaw()``: `GET <url>/json`, about 190 bytes: `{"main": {"value": "…", "raw": "44313.321", …}}`. Only `raw` is
///   used. The `timestamp` there is the time of the device's last *valid* value, not of the round, so it is ignored.
///
/// The device's own plausibility verdict (`value`, `pre`, `rate`, `error`) is ignored, the job judges itself.
public struct AIOnTheEdgeSource: MeterSource {
    public struct ParseError: Error, Equatable, CustomStringConvertible {
        public let description: String
    }

    public let url: URL
    /// The name of the number in the device's configuration; `main` unless the device reads several meters.
    public let numberName: String

    /// The time zone the device's clock and file names follow; the server's by default.
    public let timeZone: TimeZone

    public init(url: URL, numberName: String = "main", timeZone: TimeZone = .current) {
        self.url = url
        self.numberName = numberName
        self.timeZone = timeZone
    }

    public func currentRaw() async throws -> String {
        struct Entry: Decodable { let raw: String? }
        let data = Data(try await fetch(url.appendingPathComponent("json")).utf8)
        let entries: [String: Entry]
        do {
            entries = try JSONDecoder().decode([String: Entry].self, from: data)
        } catch {
            throw ParseError(description: "The meter device sent no readable JSON: \(error)")
        }
        guard let raw = entries[numberName]?.raw else {
            throw ParseError(description: "The meter device's JSON has no raw value for the number \(numberName)")
        }
        return raw
    }

    public func log(since: Date, now: Date) async throws -> [MeterReading] {
        var readings = Self.parse(csv: try await fetch(url.appendingPathComponent("data")), numberName: numberName)
        if Self.needsYesterday(since: since, now: now, in: timeZone), let yesterday = Self.yesterday(from: now, in: timeZone),
           let text = try? await fetch(url.appendingPathComponent("fileserver/log/data/data_\(yesterday).csv")) {
            readings += Self.parse(csv: text, numberName: numberName)
        }
        return readings
    }

    /// Whether `since` lies before midnight of the day of `now` in `timeZone`.
    static func needsYesterday(since: Date, now: Date, in timeZone: TimeZone) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return since < calendar.startOfDay(for: now)
    }

    private func fetch(_ url: URL) async throws -> String {
        var request = URLRequest(url: url)
        request.timeoutInterval = 90
        let (data, response) = try await URLSession.shared.data(for: request)
        if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 {
            throw ParseError(description: "The meter device answered HTTP \(status)")
        }
        // Follow-up: String(bytes:encoding:) returns nil for invalid UTF-8; String(decoding:) substitutes U+FFFD. Keep until a caller decides how to handle that.
        // swiftlint:disable:next optional_data_string_conversion
        return String(decoding: data, as: UTF8.self)
    }

    /// The date of the day before `now` as the device names its log files: `2026-12-09`.
    static func yesterday(from now: Date, in timeZone: TimeZone) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let day = calendar.date(byAdding: .day, value: -1, to: now) else { return nil }
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        guard let year = parts.year, let month = parts.month, let dayOfMonth = parts.day else { return nil }
        return String(format: "%04d-%02d-%02d", year, month, dayOfMonth)
    }

    /// The readings of the number `numberName` in the body of `/data`, in the order of the lines. A line that is cut off, of
    /// another number or without a readable timestamp is left out. The first three fields are enough (the rest of the line stays in the fourth): a line
    /// without a comma after the raw value was cut off in the download and is left out, its raw value may be truncated.
    public static func parse(csv: String, numberName: String = "main") -> [MeterReading] {
        csv.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: ",", maxSplits: 3, omittingEmptySubsequences: false)
            guard fields.count == 4, fields[1] == numberName, let timestamp = date(of: fields[0]) else { return nil }
            return MeterReading(timestamp: timestamp, raw: String(fields[2]))
        }
    }

    /// `2026-12-09T18:31:57+0100` (also `+01:00` and `Z`). Parsed by hand: the device omits the colon in the offset, which
    /// not every platform's ISO 8601 parser accepts.
    static func date(of text: Substring) -> Date? {
        let chars = Array(text.trimmingCharacters(in: .whitespaces))
        guard chars.count >= 19, chars[4] == "-", chars[7] == "-", chars[10] == "T", chars[13] == ":", chars[16] == ":" else { return nil }
        func number(_ range: Range<Int>) -> Int? { Int(String(chars[range])) }
        guard let year = number(0..<4), let month = number(5..<7), let day = number(8..<10),
              let hour = number(11..<13), let minute = number(14..<16), let second = number(17..<19),
              (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second < 61 else { return nil }
        var offset = 0
        let rest = String(chars[19...])
        if rest != "Z" && !rest.isEmpty {
            let sign = rest.first == "-" ? -1 : 1
            let digits = rest.dropFirst().filter { $0 != ":" }
            guard rest.first == "+" || rest.first == "-", digits.count == 4,
                  let hours = Int(digits.prefix(2)), let minutes = Int(digits.suffix(2)) else { return nil }
            offset = sign * (hours * 3600 + minutes * 60)
        }
        // Days since 1970-01-01 of a proleptic Gregorian date (Howard Hinnant's civil algorithm).
        let shiftedYear = month <= 2 ? year - 1 : year
        let era = (shiftedYear >= 0 ? shiftedYear : shiftedYear - 399) / 400
        let yearOfEra = shiftedYear - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        let days = era * 146_097 + dayOfEra - 719_468
        return Date(timeIntervalSince1970: TimeInterval(days * 86_400 + hour * 3600 + minute * 60 + second - offset))
    }
}
