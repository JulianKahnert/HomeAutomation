//
//  QueryValues.swift
//  HAImplementations
//

import Foundation
import HAModels
import Shared

/// A query of values as an automation (glossary: Abfrage-Automation): on its schedule it asks the adapter for values that
/// HomeKit does not report by itself and reports each answer as a change with the automation's name as its origin. It
/// replaces the adapter's own poll (battery, temperature and humidity every three hours) and the valve job; the
/// schedule lives here and nowhere else.
///
/// It runs on the grid of its period (minutes since midnight), once after a server start and, for the properties, every
/// minute while a kind has no value at all yet (a fresh installation, or a deploy before the first inventory).
public struct QueryValues: Automatable {
    /// What the automation asks for.
    public enum Source: Codable, Sendable, Equatable {
        /// Every readable property of these kinds, in every home.
        case properties([CharacteristicsType])
        /// Valve position and temperature offset of the Eve thermostats paired over Matter, one read per thermostat.
        case thermostatValves
    }

    public static let sensorsName = "query-sensors"
    public static let valvesName = "query-valves"

    /// Battery, temperature and humidity every three hours.
    public static func sensors() -> QueryValues {
        QueryValues(sensorsName, source: .properties([.batterySensor, .temperatureSensor, .relativeHumiditySensor]), every: .minutes(180))
    }

    /// The valves of the Eve thermostats every five minutes.
    public static func valves() -> QueryValues {
        QueryValues(valvesName, source: .thermostatValves, every: .minutes(5))
    }

    public var isActive = true
    public let name: String
    public let source: Source
    /// The period in minutes.
    public let everyMinutes: Int
    /// A run is cut by nothing: a trigger while it still reads is dropped.
    public var lanePolicy: LanePolicy { .skipWhileRunning }
    /// The queries run too often to show in the run history; a failing read is logged.
    public var recordsRuns: Bool { false }

    private static let disturbances = Disturbances<Thermostat>()

    public init(_ name: String, source: Source, every period: Duration) {
        self.name = name
        self.source = source
        self.everyMinutes = max(1, Int(period.components.seconds / 60))
    }

    public func shouldTrigger(with event: HomeEvent, using homeManager: HomeManagable) async throws -> Bool {
        switch event {
        case .serverStarted:
            return true
        case .time(let date):
            let calendar = Calendar.current
            let minuteOfDay = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
            if minuteOfDay % everyMinutes == 0 { return true }
            guard case .properties(let kinds) = source else { return false }
            for kind in kinds where await homeManager.states(of: kind).isEmpty { return true }
            return false
        case .change, .sunrise, .sunset, .configDeployed:
            return false
        }
    }

    public func execute(using homeManager: HomeManagable) async throws {
        switch source {
        case .properties(let kinds):
            do {
                let count = try await homeManager.query(kinds, origin: .job(name))
                log.info("Queried the properties", metadata: ["kinds": "\(kinds.map(\.rawValue))", "count": "\(count)"])
            } catch {
                log.warning("Failed to query the properties, the adapter may not be connected", metadata: ["error": "\(error)"])
            }
        case .thermostatValves:
            await queryValves(using: homeManager)
        }
    }

    /// One thermostat per call: one that does not answer delays only its own read and is logged once per disturbance.
    private func queryValves(using homeManager: HomeManagable) async {
        let thermostats: [Thermostat]
        do {
            thermostats = try await homeManager.listThermostats()
        } catch {
            log.debug("Thermostats not listed, the adapter may not be connected", metadata: ["error": "\(error)"])
            return
        }
        let origin = Origin.job(name)
        for thermostat in thermostats {
            do {
                for item in try await homeManager.readThermostat(thermostat) {
                    await homeManager.feed(item, origin: origin)
                }
                if await Self.disturbances.recovered(thermostat) {
                    log.info("Thermostat readable again", metadata: ["thermostat": "\(thermostat)"])
                }
            } catch {
                if await Self.disturbances.began(thermostat) {
                    log.warning("Failed to read thermostat", metadata: ["thermostat": "\(thermostat)", "error": "\(error)"])
                } else {
                    log.debug("Thermostat still not readable", metadata: ["thermostat": "\(thermostat)", "error": "\(error)"])
                }
            }
        }
    }

    public func triggerSummary(for event: HomeEvent, using homeManager: HomeManagable) async -> String? {
        switch source {
        case .properties(let kinds): return kinds.map(\.rawValue).joined(separator: ", ")
        case .thermostatValves: return "thermostat valves"
        }
    }
}
