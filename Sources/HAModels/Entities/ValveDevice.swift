//
//  ValveDevice.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 13.02.25.
//

import Shared

open class ValveDevice: Codable, @unchecked Sendable, Log {
    public let valveQuery: FunctionQuery

    public init(valveQuery: FunctionQuery) {
        self.valveQuery = valveQuery
    }

    public func turn(on active: Bool, with homeManager: HomeManagable) async {
        await homeManager.perform(.setValve(valveQuery, active: active))
    }

}
