//
//  HomeKitVendorTypes.swift
//  HAHomeKitModels
//

/// Vendor characteristics that appear in no Apple header (HomeKit reports them as "Custom"). Kept by hand; the
/// table of Apple's types is generated, see `Generated/HomeKitTypes.generated.swift`.
public enum HomeKitVendorCharacteristicType: String, Sendable, CaseIterable {
    /// Eve: valve position in percent (UInt8, 0...100, read + notify), e.g. on the Eve Thermo.
    case eveValvePosition = "E863F12E-079E-48FF-8F27-9C2605A29F52"
}

/// Where an Eve Thermo paired over Matter keeps what HomeKit does not show: the valve position and the temperature
/// offset. Read with the Matter attribute request; the AdapterBridge interprets the values.
public enum EveMatterAttributes {
    /// The endpoint that carries the Thermostat cluster and the Eve vendor cluster.
    public static let endpointID: UInt16 = 1
    public static let eveClusterID: UInt32 = 0x130A_FC01
    /// Valve opening in percent (unsigned integer).
    public static let valvePositionAttributeID: UInt32 = 0x130A_0018
    public static let thermostatClusterID: UInt32 = 0x0201
    /// Thermostat `LocalTemperatureCalibration` (int8, 0.1 degree Celsius).
    public static let localTemperatureCalibrationAttributeID: UInt32 = 0x0010
    public static let descriptorClusterID: UInt32 = 0x001D
    public static let serverListAttributeID: UInt32 = 0x0001
}
