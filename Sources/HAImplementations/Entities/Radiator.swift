//
//  Radiator.swift
//  HAImplementations
//

import Foundation
import HAModels

/// A thermostat that shows up as heating switch plus target temperature, e.g. the Eve Thermo.
public final class Radiator: RadiatorDevice, @unchecked Sendable {
    public convenience init(query: DeviceQuery) {
        self.init(heatingQuery: FunctionQuery(query, kind: .heating),
                  targetTemperatureQuery: FunctionQuery(query, kind: .targetTemperature))
    }
}
