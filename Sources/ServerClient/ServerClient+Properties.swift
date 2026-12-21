//
//  ServerClient+Properties.swift
//  ServerClient
//

import Foundation
import HAModels

/// A property of the server's directory with its current value (`GET /properties`).
public struct PropertyInfo: Sendable, Equatable {
    public let key: PropertyKey
    /// The home it stands in, whichever level it hangs on.
    public let homeID: HomeID
    /// The current value; `nil` for a property without one.
    public let value: Value?
    /// Since when the property has ``value``.
    public let since: Date?
    /// When it last reported, an unchanged value included.
    public let lastReport: Date?

    public init(key: PropertyKey, homeID: HomeID, value: Value? = nil, since: Date? = nil, lastReport: Date? = nil) {
        self.key = key
        self.homeID = homeID
        self.value = value
        self.since = since
        self.lastReport = lastReport
    }
}

extension ServerClient {
    /// The directory of properties with their current values; a property this client does not know the type of is left out.
    public func getProperties() async throws -> [PropertyInfo] {
        switch try await client.getProperties() {
        case .ok(let answer):
            return try answer.body.json.compactMap(PropertyInfo.init)
        case .badRequest(let problem):
            throw ServerClientError.badRequest(detail: (try? problem.body.json.detail) ?? (try? problem.body.json.title))
        case .undocumented(let status, _):
            throw ServerClientError(undocumentedStatus: status)
        }
    }
}

extension PropertyInfo {
    init?(_ info: Components.Schemas.PropertyInfo) {
        guard let key = PropertyKey(info.key), let home = UUID(uuidString: info.place.homeId) else { return nil }
        let current = info.current.map { EntityHistoryItem($0, key: key) }
        self.init(key: key, homeID: HomeID(home), value: current?.value, since: current?.timestamp, lastReport: info.lastReport)
    }
}
