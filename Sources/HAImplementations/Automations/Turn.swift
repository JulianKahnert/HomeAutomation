//
//  TurnOff.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 20.07.24.
//

import Foundation
import HAModels

public struct Turn: Automatable {
    public enum State: String, Sendable, Codable {
        // `on` is the Codable value stored in the deployed config JSON, and the config repo uses `.on`; renaming it would change both.
        // swiftlint:disable:next identifier_name
        case on, off
    }
    public var isActive = true
    public let name: String
    public let state: State
    public let time: Time
    public let onlyBeforeSunrise: Bool
    public let switches: [SwitchDevice]
    public let heatSwitches: [HeatSwitch]
    /// The home the automation acts in: its sunrise follows that home's location (the home of the first switch).
    private var home: HomeName { (switches.first?.switchQuery.home ?? heatSwitches.first?.heatSwitchQuery.home) ?? HomeName("") }
    public init(_ state: State, _ name: String, at time: Time, onlyBeforeSunrise: Bool = false, switches: [SwitchDevice], heatSwitches: [HeatSwitch] = []) {
        self.name = name
        self.state = state
        self.time = time
        self.onlyBeforeSunrise = onlyBeforeSunrise
        self.switches = switches
        self.heatSwitches = heatSwitches
    }

    public func shouldTrigger(with event: HomeEvent, using homeManager: HomeManagable) async throws -> Bool {
        if onlyBeforeSunrise {
            let isTimeEqual = time.isEqual(event, home: FunctionQuery.all(in: self).first?.home)
            guard isTimeEqual else { return false }

            // Uses Sun.sunriseElevation — the same method ClockJob uses to
            // emit .sunrise events — so both always agree on the sunrise minute.
            guard let location = await homeManager.getLocation(of: home) else {
                log.warning("Not turning before sunrise: the config names no location for the home", metadata: ["home": "\(home)"])
                return false
            }
            guard case .time(let date) = event else { return false }
            guard let elevation = Sun.sunriseElevation(for: date, latitude: location.latitude, longitude: location.longitude) else {
                assertionFailure("Failed to get sunrise time")
                return true
            }

            return elevation == .below
        } else {
            return time.isEqual(event, home: FunctionQuery.all(in: self).first?.home)
        }
    }

    public func execute(using homeManager: HomeManagable) async throws {
        log.debug("Turning devices \(state == .on ? "on" : "off")")
        for device in switches {
            switch state {
            case .on:
                await device.turnOn(with: homeManager)
            case .off:
                await device.turnOff(with: homeManager)
            }
        }

        for heatSwitch in heatSwitches {
            switch state {
            case .on:
                await heatSwitch.turn(on: true, with: homeManager)
            case .off:
                await heatSwitch.turn(on: false, with: homeManager)
            }
        }
    }
}
