//
//  GenericSwitch.swift
//
//
//  Created by Julian Kahnert on 03.07.24.
//

import Foundation
import HAModels

public final class GenericSwitch: SwitchDevice, @unchecked Sendable {
    public convenience init(query: DeviceQuery, skipColorTemperature: Bool = false) {
        self.init(switchQuery: FunctionQuery(query, kind: .switcher),
                  brightnessQuery: nil,
                  colorTemperatureQuery: nil,
                  rgbQuery: nil,
                  skipColorTemperature: skipColorTemperature)
    }
}
