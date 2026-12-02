//
//  IkeaMyggsprayMotion.swift
//  
//
//  Created by Julian Kahnert on 03.07.24.
//

import Foundation
import HAModels

public final class IkeaMyggsprayMotion: MotionSensorDevice, @unchecked Sendable {
    public convenience init(query: DeviceQuery) {
        self.init(motionSensorQuery: FunctionQuery(query, kind: .motionSensor),
                  lightSensorQuery: FunctionQuery(query, kind: .lightSensor),
                  batterySensorQuery: FunctionQuery(query, kind: .batterySensor))
    }
}
