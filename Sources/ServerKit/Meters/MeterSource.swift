//
//  MeterSource.swift
//  HomeAutomationServer
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One reading of a meter as the device reports it.
public struct MeterSample: Sendable, Equatable {
    /// The reading as text, as the device read it from the dials (`44313.321`); the digits it could not read are `N`.
    public let value: String
    /// The device's own verdict; `nil` or empty when it found nothing wrong.
    public let errorText: String?
    /// The digits the device read before it judged them; the job logs it next to the error text. `nil` when the device sends none.
    public let raw: String?

    public init(value: String, errorText: String? = nil, raw: String? = nil) {
        self.value = value
        self.errorText = errorText
        self.raw = raw
    }
}

/// Where a ``MeterReadingJob`` gets its readings from.
public protocol MeterSource: Sendable {
    func read() async throws -> MeterSample
}

/// Reads the meter camera of the AI-on-the-edge-device firmware (ESP32-CAM) over HTTP: `GET <url>/json`, whose body is
/// `{"main": {"value": "44313.321", "raw": "44313.321", "pre": "44313.321", "error": "no error", "rate": "...", "timestamp": "..."}}`.
///
/// Without a plausible reading the device leaves `value` empty and says why in `error`; then the raw digits are the sample's
/// value, so the job can log what the device saw. The device's own timestamp and `pre` are ignored: after a reboot it sends
/// 1970 dates, and the reading carries the server's time.
public struct AIOnTheEdgeSource: MeterSource {
    public struct ParseError: Error, Equatable, CustomStringConvertible {
        public let description: String
    }

    public let url: URL
    /// The name of the number in the device's configuration; `main` unless the device reads several meters.
    public let numberName: String

    public init(url: URL, numberName: String = "main") {
        self.url = url
        self.numberName = numberName
    }

    public func read() async throws -> MeterSample {
        var request = URLRequest(url: url.appendingPathComponent("json"))
        request.timeoutInterval = 10
        let (data, response) = try await URLSession.shared.data(for: request)
        if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 {
            throw ParseError(description: "The meter device answered HTTP \(status)")
        }
        return try Self.parse(json: data)
    }

    /// The sample of the number `numberName` in the body of `/json`.
    public static func parse(json data: Data, numberName: String = "main") throws -> MeterSample {
        struct Entry: Decodable {
            let value: String?
            let raw: String?
            let error: String?
        }
        let entries: [String: Entry]
        do {
            entries = try JSONDecoder().decode([String: Entry].self, from: data)
        } catch {
            throw ParseError(description: "The meter device sent no readable JSON: \(error)")
        }
        guard let entry = entries[numberName] else {
            throw ParseError(description: "The meter device's JSON has no number named \(numberName)")
        }
        let value = entry.value.flatMap { $0.isEmpty ? nil : $0 } ?? entry.raw ?? ""
        return MeterSample(value: value, errorText: entry.error, raw: entry.raw)
    }

    /// The sample of the newest line of the number `numberName` in the body of `/data` (CSV:
    /// `timestamp,numberName,rawValue,value,preValue,rate,changeAbsolute,errorText,digit confidences…`). The error text
    /// may contain commas only in the digits that follow it, so the first eight fields are enough.
    public static func parse(csv: String, numberName: String = "main") throws -> MeterSample {
        for line in csv.split(whereSeparator: \.isNewline).reversed() {
            let fields = line.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
            guard fields.count >= 8, fields[1] == numberName else { continue }
            let raw = String(fields[2])
            let value = String(fields[3])
            return MeterSample(value: value.isEmpty ? raw : value, errorText: String(fields[7]), raw: raw)
        }
        throw ParseError(description: "The meter device's CSV has no line for the number \(numberName)")
    }
}
