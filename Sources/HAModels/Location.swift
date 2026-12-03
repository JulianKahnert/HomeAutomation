//
//  Location.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 05.02.25.
//

import Foundation

public struct Location: Sendable, Codable, Equatable {
    public let latitude: Double
    public let longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

/// The location of one home (glossary: Zuhause), named by the configuration at the home: weather, electricity price and
/// sunrise of an automation follow the home it acts in.
public struct HomeLocation: Sendable, Codable, Equatable {
    public let home: HomeName
    public let location: Location
    /// The IANA name of the time zone the home lives in (`Europe/Berlin`); `nil` names none, which counts as ``HeatingRoomSources/defaultTimeZone``.
    public let timeZone: String?

    public init(home: HomeName, location: Location, timeZone: String? = nil) {
        self.home = home
        self.location = location
        self.timeZone = timeZone
    }

    /// The time zone of the home; the default one for a home that names none or one this system does not know.
    public var resolvedTimeZone: TimeZone { timeZone.flatMap(TimeZone.init(identifier:)) ?? HeatingRoomSources.defaultTimeZone }
}

/// The configuration names no location for this home, so nothing that depends on the sun or the weather can run in it.
public struct MissingLocation: Error, CustomStringConvertible {
    public let home: HomeName
    public init(home: HomeName) { self.home = home }
    public var description: String { "The configuration names no location for the home '\(home)'" }
}

/// Where the location of a home comes from. The server passes the config service, so a deploy with a new location counts
/// at once instead of after a restart.
public protocol LocationProviding: Sendable {
    /// The location of `home`; `nil` for a home the configuration does not name (there is no standard location).
    func location(of home: HomeName) async -> Location?
}

/// A fixed location is the location of every home, for tests and previews.
extension Location: LocationProviding {
    public func location(of home: HomeName) async -> Location? { self }
}
