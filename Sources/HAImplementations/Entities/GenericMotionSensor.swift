//
//  GenericMotionSensor.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 12.07.24.
//

import Foundation
import HAModels

public final class GenericMotionSensor: MotionSensorDevice, @unchecked Sendable {
    public convenience init(query: DeviceQuery) {
        self.init(motionSensorQuery: FunctionQuery(query, kind: .motionSensor),
                  lightSensorQuery: nil,
                  batterySensorQuery: FunctionQuery(query, kind: .batterySensor))
    }
}
