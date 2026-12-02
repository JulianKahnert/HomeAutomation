//
//  AirSensorDevice.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 13.02.25.
//

import Foundation
import Shared

open class AirSensorDevice: Codable, @unchecked Sendable, Log {
    /// Current Temperature
    public let temperatureSensorQuery: FunctionQuery

    /// Current Relative Humidity
    public let relativeHumiditySensorQuery: FunctionQuery

    /// Carbon dioxide Level
    public let carbonDioxideSensorQuery: FunctionQuery?

    /// PM2.5 Density
    public let pmDensitySensorQuery: FunctionQuery?

    /// Carbon dioxide Level
    public let batterySensorQuery: FunctionQuery?

    /// Air Quality
    public let airQualitySensorQuery: FunctionQuery?

    public init(temperatureSensorQuery: FunctionQuery, relativeHumiditySensorQuery: FunctionQuery, carbonDioxideSensorQuery: FunctionQuery?, pmDensitySensorQuery: FunctionQuery?, batterySensorQuery: FunctionQuery?, airQualitySensorQuery: FunctionQuery?) {
        self.temperatureSensorQuery = temperatureSensorQuery
        self.relativeHumiditySensorQuery = relativeHumiditySensorQuery
        self.carbonDioxideSensorQuery = carbonDioxideSensorQuery
        self.pmDensitySensorQuery = pmDensitySensorQuery
        self.batterySensorQuery = batterySensorQuery
        self.airQualitySensorQuery = airQualitySensorQuery
    }

}
