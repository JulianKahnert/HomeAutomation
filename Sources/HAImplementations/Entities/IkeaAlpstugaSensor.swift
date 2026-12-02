//
//  IkeaAlpstugaSensor.swift
//  
//
//  Created by Julian Kahnert on 03.07.24.
//

import Foundation
import HAModels

public final class IkeaAlpstugaSensor: AirSensorDevice, @unchecked Sendable {
    public convenience init(query: DeviceQuery) {
        self.init(temperatureSensorQuery: FunctionQuery(query, kind: .temperatureSensor),
                  relativeHumiditySensorQuery: FunctionQuery(query, kind: .relativeHumiditySensor),
                  carbonDioxideSensorQuery: FunctionQuery(query, kind: .carbonDioxideSensorId),
                  pmDensitySensorQuery: FunctionQuery(query, kind: .pmDensitySensor),
                  batterySensorQuery: nil,
                  airQualitySensorQuery: FunctionQuery(query, kind: .airQualitySensor))
    }
}
