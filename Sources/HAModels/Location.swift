//
//  Location.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 05.02.25.
//

public struct Location: Sendable, Codable, Equatable {
    public let latitude: Double
    public let longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

/// Where the current location comes from. A `Location` is its own fixed source; the server passes the config service,
/// so a deploy with a new location counts at once instead of after a restart.
public protocol LocationProviding: Sendable {
    var currentLocation: Location { get async }
}

extension Location: LocationProviding {
    public var currentLocation: Location { get async { self } }
}
