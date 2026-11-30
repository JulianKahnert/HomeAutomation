//
//  HomeEvent.swift
//
//
//  Created by Julian Kahnert on 01.07.24.
//

import Foundation

public enum HomeEvent: Codable, Sendable {
    /// A property reported a value; the reading carries the place the device stood at when it reported.
    case change(Reading)
    case time(date: Date)
    /// The sun rose at this home (glossary: Sonnenereignis); an automation of another home does not react.
    case sunrise(HomeName)
    case sunset(HomeName)
    /// The server process started. Fires once per start, before the adapter has connected.
    case serverStarted
    /// A configuration was deployed through `POST /config`. Fires once per deploy, after it is stored.
    case configDeployed
}

extension HomeEvent: CustomStringConvertible, Equatable {
    public var description: String {
        switch self {
        case .change(let reading):
            return "change(\(reading))"
        case .time(date: let date):
            // in the "time" we do not use seconds/milliseconds because we use this for Equatable check
            return "time(\(date.formatted(date: .numeric, time: .shortened)))"
        case .sunrise(let home):
            return "sunrise(\(home))"
        case .sunset(let home):
            return "sunset(\(home))"
        case .serverStarted:
            return "serverStarted"
        case .configDeployed:
            return "configDeployed"
        }
    }

    // time will only compared hour/minute
    public static func == (lhs: HomeEvent, rhs: HomeEvent) -> Bool {
        return lhs.description == rhs.description
    }
}
