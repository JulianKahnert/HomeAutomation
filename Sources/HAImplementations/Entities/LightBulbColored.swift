//
//  LightBulbColored.swift
//
//
//  Created by Julian Kahnert on 03.07.24.
//

import Foundation
import HAModels

public final class LightBulbColored: SwitchDevice, @unchecked Sendable {
    public convenience init(query: DeviceQuery, skipColorTemperature: Bool = false) {
        self.init(switchQuery: FunctionQuery(query, kind: .switcher),
                  brightnessQuery: FunctionQuery(query, kind: .brightness),
                  colorTemperatureQuery: FunctionQuery(query, kind: .colorTemperature),
                  rgbQuery: FunctionQuery(query, kind: .color),
                  skipColorTemperature: skipColorTemperature)
    }
}
