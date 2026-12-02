//
//  MotionSensorDevice.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 12.02.25.
//

import Foundation
import Shared

open class MotionSensorDevice: Codable, @unchecked Sendable, Log {

    public let motionSensorQuery: FunctionQuery
    public let lightSensorQuery: FunctionQuery?
    public let batterySensorQuery: FunctionQuery?

    public init(motionSensorQuery: FunctionQuery, lightSensorQuery: FunctionQuery?, batterySensorQuery: FunctionQuery?) {
        self.motionSensorQuery = motionSensorQuery
        self.lightSensorQuery = lightSensorQuery
        self.batterySensorQuery = batterySensorQuery
    }

    /// Whether motion is detected: any motion sensor that fits the query counts.
    /// - Throws: when no sensor that fits has a state.
    public func motionDetectedState(with homeManager: HomeManagable) async throws -> Bool {
        let items = await homeManager.getCurrentEntities(matching: motionSensorQuery)
        guard !items.isEmpty else { throw OptionalError.notFound }
        var detected = false
        for item in items where try item.motionDetected.get(with: log) { detected = true }
        return detected
    }

    /// The illuminance of the room: every light sensor that fits counts, and the brightest one decides, so the room is
    /// only dark when all of them say so.
    /// - Throws: when no sensor that fits has a state.
    public func illuminanceState(with homeManager: HomeManagable) async throws -> Measurement<UnitIlluminance> {
        let lightSensorQuery = try lightSensorQuery.get(with: log)
        let items = await homeManager.getCurrentEntities(matching: lightSensorQuery)
        guard !items.isEmpty else { throw OptionalError.notFound }
        let readings = try items.map { try $0.illuminance.get(with: log) }
        return try readings.max { $0.converted(to: .lux).value < $1.converted(to: .lux).value }.get(with: log)
    }

}
