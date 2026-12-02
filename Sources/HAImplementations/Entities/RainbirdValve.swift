//
//  RainbirdValve.swift
//
//
//  Created by Julian Kahnert on 03.07.24.
//

import Foundation
import HAModels

public final class RainbirdValve: ValveDevice, @unchecked Sendable {
    public convenience init(query: DeviceQuery) {
        self.init(valveQuery: FunctionQuery(query, kind: .valve))
    }
}
