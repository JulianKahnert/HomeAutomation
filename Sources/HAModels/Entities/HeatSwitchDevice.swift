//
//  HeatSwitchDevice.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 13.02.25.
//

import Shared

open class HeatSwitchDevice: Codable, @unchecked Sendable, Log {
    public let heatSwitchQuery: FunctionQuery

    public init(heatSwitchQuery: FunctionQuery) {
        self.heatSwitchQuery = heatSwitchQuery
    }

    public func turn(on active: Bool, with homeManager: HomeManagable) async {
        await homeManager.perform(.setHeating(heatSwitchQuery, active: active))
    }

}
