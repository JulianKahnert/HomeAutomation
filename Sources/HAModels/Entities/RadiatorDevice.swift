//
//  RadiatorDevice.swift
//  HAModels
//

import Shared

/// A radiator thermostat (glossary: radiator). Named by capability, not by manufacturer: other
/// manufacturers than Eve may follow.
open class RadiatorDevice: Codable, @unchecked Sendable, Log {
    /// `Active` of the HeaterCooler service: written `false` to switch the radiator off.
    public let heatingQuery: FunctionQuery
    /// The heating threshold, the target temperature the radiator holds.
    public let targetTemperatureQuery: FunctionQuery

    /// The radiator's own temperature measurement: another function of the same device as `heatingQuery`.
    public var temperatureQuery: FunctionQuery { sibling(.temperatureSensor) }
    /// The radiator's valve opening in percent (same device as `heatingQuery`).
    public var valvePositionQuery: FunctionQuery { sibling(.valvePosition) }

    private func sibling(_ characteristic: CharacteristicsType) -> FunctionQuery {
        FunctionQuery(home: heatingQuery.home, room: heatingQuery.room, kind: characteristic, device: heatingQuery.device, function: nil)
    }

    public init(heatingQuery: FunctionQuery, targetTemperatureQuery: FunctionQuery) {
        self.heatingQuery = heatingQuery
        self.targetTemperatureQuery = targetTemperatureQuery
    }

    /// Sets the radiator active and writes its target temperature.
    public func setTarget(_ celsius: Double, with homeManager: HomeManagable) async {
        await homeManager.perform(.setHeating(heatingQuery, active: true))
        await homeManager.perform(.setTargetTemperature(targetTemperatureQuery, celsius: celsius))
    }

    /// Writes the radiator off (`Active = 0`); frost and valve protection stay with the thermostat itself.
    public func turnOff(with homeManager: HomeManagable) async {
        await homeManager.perform(.setHeating(heatingQuery, active: false))
    }

}
