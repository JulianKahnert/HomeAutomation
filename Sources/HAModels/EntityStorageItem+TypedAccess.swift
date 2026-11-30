//
//  EntityStorageItem+TypedAccess.swift
//  HAModels
//

import Foundation

/// The typed view of the one generic value. Nothing here is stored: every accessor reads ``EntityStorageItem/key``
/// and ``EntityStorageItem/value`` and answers `nil` when the item carries another kind. A new value kind needs
/// no accessor; automations that want one for it add a line here.
public extension EntityStorageItem {
    /// Motion detection state (true if motion detected)
    var motionDetected: Bool? { bool(.motionSensor) }

    /// Light level measurement in lux
    var illuminance: Measurement<UnitIlluminance>? { number(.lightSensor).map { Measurement(value: $0, unit: .lux) } }

    /// Device power state (true if on, false if off)
    var isDeviceOn: Bool? { bool(.switcher) }
    /// Whether the fireplace of a room burns.
    var isFireplaceOn: Bool? { bool(.fireplaceState) }

    /// Light brightness level (0-100)
    var brightness: Int? { int(.brightness) }

    /// Color temperature normalized to 0...1 (warm...cold), normalized from HomeKit's mired value using the device's min/max
    var colorTemperature: Float? { number(.colorTemperature).map(Float.init) }

    /// RGB color value
    var color: RGB? {
        guard case .text(let text)? = value(ifType: .color) else { return nil }
        let parts = text.split(separator: " ").compactMap { Float($0) }
        return parts.count == 3 ? RGB(red: parts[0], green: parts[1], blue: parts[2]) : nil
    }

    /// Contact sensor state (true if open, false if closed)
    var isContactOpen: Bool? { bool(.contactSensor) }

    /// Door lock state (true if locked, false if unlocked)
    var isDoorLocked: Bool? { bool(.lock) }

    /// Battery state of charge percentage (0-100)
    var stateOfCharge: Int? { int(.batterySensor) }

    /// Heater active state (true if heating)
    var isHeaterActive: Bool? { bool(.heating) }

    /// Temperature measurement in Celsius
    var temperatureInC: Measurement<UnitTemperature>? { number(.temperatureSensor).map { Measurement(value: $0, unit: .celsius) } }

    /// Relative humidity percentage (0-100)
    var relativeHumidity: Double? { number(.relativeHumiditySensor) }

    /// Carbon dioxide level in ppm
    var carbonDioxideSensorId: Int? { int(.carbonDioxideSensorId) }

    /// Particulate matter density (PM2.5/PM10)
    var pmDensity: Double? { number(.pmDensitySensor) }

    /// Air quality index
    var airQuality: Int? { int(.airQualitySensor) }

    /// Valve open state (true if open)
    var valveOpen: Bool? { bool(.valve) }

    /// Thermostat target temperature in Celsius
    var targetTemperatureInC: Double? { number(.targetTemperature) }

    /// Thermostat target mode
    var heatingMode: HeatingMode? { int(.heatingMode).flatMap(HeatingMode.init(rawValue:)) }

    /// Valve opening in percent (0-100), Eve custom characteristic
    var valvePositionPercent: Int? { int(.valvePosition) }

    /// Thermostat temperature offset in Celsius, already included in the temperature it reports
    var temperatureCalibrationInC: Double? { number(.temperatureCalibration) }

    /// Electricity price in EUR per kWh
    var energyPriceInEURPerKWh: Double? { number(.energyPrice) }

    /// The deadline of a window, a server-owned state
    var deadline: Deadline? {
        guard case .text(let text)? = value(ifType: .deadline) ?? value(ifType: .fireplaceQuestion) else { return nil }
        return Deadline(text: text)
    }
}

private extension EntityStorageItem {
    /// The value when the entity of the item has the characteristic type `type`, `nil` otherwise.
    func value(ifType type: CharacteristicsType) -> Value? {
        key.type == type ? value : nil
    }

    func bool(_ type: CharacteristicsType) -> Bool? {
        guard case .bool(let bool)? = value(ifType: type) else { return nil }
        return bool
    }

    func number(_ type: CharacteristicsType) -> Double? {
        guard case .number(let number)? = value(ifType: type) else { return nil }
        return number
    }

    func int(_ type: CharacteristicsType) -> Int? {
        number(type).flatMap { Int(exactly: $0) }
    }
}

/// The typed creators for tests, fixtures and the adapter. The item keeps the value of its entity's kind: an item
/// carries one value, so a caller passes one.
public extension EntityStorageItem {
    init(
        key: PropertyKey,
        timestamp: Date = Date(),
        motionDetected: Bool? = nil,
        illuminance: Measurement<UnitIlluminance>? = nil,
        isDeviceOn: Bool? = nil,
        isFireplaceOn: Bool? = nil,
        brightness: Int? = nil,
        colorTemperature: Float? = nil,
        color: RGB? = nil,
        isContactOpen: Bool? = nil,
        isDoorLocked: Bool? = nil,
        stateOfCharge: Int? = nil,
        isHeaterActive: Bool? = nil,
        temperatureInC: Measurement<UnitTemperature>? = nil,
        relativeHumidity: Double? = nil,
        carbonDioxideSensorId: Int? = nil,
        pmDensity: Double? = nil,
        airQuality: Int? = nil,
        valveOpen: Bool? = nil,
        targetTemperatureInC: Double? = nil,
        heatingMode: HeatingMode? = nil,
        valvePositionPercent: Int? = nil,
        temperatureCalibrationInC: Double? = nil,
        energyPriceInEURPerKWh: Double? = nil,
        deadline: Deadline? = nil,
        origin: Origin = .homekit,
        lastReport: Date? = nil
    ) {
        let candidates: [(CharacteristicsType, Value?)] = [
            (.motionSensor, motionDetected.map { .bool($0) }),
            (.lightSensor, illuminance.map { .number($0.converted(to: .lux).value) }),
            (.switcher, isDeviceOn.map { .bool($0) }),
            (.fireplaceState, isFireplaceOn.map { .bool($0) }),
            (.brightness, brightness.map { .number(Double($0)) }),
            (.colorTemperature, colorTemperature.map { .number(Double($0)) }),
            (.color, color.map { .text("\($0.red) \($0.green) \($0.blue)") }),
            (.contactSensor, isContactOpen.map { .bool($0) }),
            (.lock, isDoorLocked.map { .bool($0) }),
            (.batterySensor, stateOfCharge.map { .number(Double($0)) }),
            (.heating, isHeaterActive.map { .bool($0) }),
            (.temperatureSensor, temperatureInC.map { .number($0.converted(to: .celsius).value) }),
            (.relativeHumiditySensor, relativeHumidity.map { .number($0) }),
            (.carbonDioxideSensorId, carbonDioxideSensorId.map { .number(Double($0)) }),
            (.pmDensitySensor, pmDensity.map { .number($0) }),
            (.airQualitySensor, airQuality.map { .number(Double($0)) }),
            (.valve, valveOpen.map { .bool($0) }),
            (.targetTemperature, targetTemperatureInC.map { .number($0) }),
            (.heatingMode, heatingMode.map { .number(Double($0.rawValue)) }),
            (.valvePosition, valvePositionPercent.map { .number(Double($0)) }),
            (.temperatureCalibration, temperatureCalibrationInC.map { .number($0) }),
            (.energyPrice, energyPriceInEURPerKWh.map { .number($0) }),
            (key.type == .fireplaceQuestion ? .fireplaceQuestion : .deadline, deadline.map { .text($0.text) })
        ]
        // A caller passes the one value of the entity's kind; a value of another kind is a mistake of the test that wrote it.
        assert(candidates.filter { $0.1 != nil }.allSatisfy { $0.0 == key.type } && candidates.count { $0.1 != nil } <= 1,
               "EntityStorageItem(key:…) takes one value, of the kind \(key.type)")
        // Only the value of the entity's own kind counts: the kind of an item is the characteristic type of its entity.
        let first = candidates.first { $0.0 == key.type && $0.1 != nil }
        self.init(key: key, timestamp: timestamp, uncheckedValue: first?.1, origin: origin, lastReport: lastReport)
    }
}
