//
//  WindowContactSensor.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 20.07.24.
//

import Foundation
import HAModels

public final class WindowContactSensor: ContactSensorDevice, @unchecked Sendable {
    public convenience init(query: DeviceQuery) {
        self.init(contactSensorQuery: FunctionQuery(query, kind: .contactSensor),
                  batterySensorQuery: FunctionQuery(query, kind: .batterySensor))
    }
}
