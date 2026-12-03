//
//  ServerClientError.swift
//  ServerClient
//

import Foundation

/// Why a write to the server did not come back as `200`.
public enum ServerClientError: Error, Equatable, LocalizedError, Sendable {
    /// The server did not get to the change in time (503). The change is queued in memory and runs unless the server restarts first.
    case busy
    /// The server refused the change (409): its stored configuration is incomplete, so it could not store the change.
    case configIncomplete
    /// The server has nothing under the id asked for (404).
    case notFound
    /// The server refused the request as a whole (400): `detail` says why, when it does.
    case badRequest(detail: String?)
    /// The server answered with another status than the route documents.
    case unexpected(status: Int)

    /// The error for an undocumented status of a write route.
    init(undocumentedStatus status: Int) {
        self = status == 503 ? .busy : .unexpected(status: status)
    }

    public var errorDescription: String? {
        switch self {
        case .busy:
            "The server is busy. The change is queued and applies in a moment."
        case .configIncomplete:
            "The server's stored configuration is incomplete, so it cannot store the change. Deploy the configuration to fix it."
        case .notFound:
            "The server has no such item."
        case .badRequest(let detail):
            "The server refused the request" + (detail.map { ": \($0)" } ?? ".")
        case .unexpected(let status):
            "The server answered unexpectedly (status \(status))."
        }
    }
}
