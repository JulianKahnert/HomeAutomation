//
//  Untitled.swift
//  
//
//  Created by Julian Kahnert on 03.07.24.
//

import Foundation
import HAModels

public final class EveThermo: HeatSwitchDevice, @unchecked Sendable {
    public convenience init(query: DeviceQuery) {
        self.init(heatSwitchQuery: FunctionQuery(query, kind: .heating))
    }
}
