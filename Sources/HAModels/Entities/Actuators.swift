//
//  Actuators.swift
//  
//
//  Created by Julian Kahnert on 01.07.24.
//

import Foundation

public final class HeatSwitch: HeatSwitchDevice, @unchecked Sendable {
    public convenience init(query: DeviceQuery) {
        self.init(heatSwitchQuery: FunctionQuery(query, kind: .heating))
    }
}
