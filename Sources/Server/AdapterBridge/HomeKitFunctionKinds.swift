//
//  HomeKitFunctionKinds.swift
//  HomeAutomationServer
//

import HAHomeKitModels

/// Which kind of function a HomeKit service is: the HomeKit side of the directory, next to the other HomeKit
/// vocabulary of the AdapterBridge. The service types come from the generated table.
extension DeviceFunctionKind {
    private static let appleBase = "-0000-1000-8000-0026BB765291"

    /// The full upper case text of a service type: HomeKit writes the short number (`"80"`) as well as the UUID.
    private static func normalised(_ type: String) -> String {
        let upper = type.uppercased()
        guard upper.count <= 8, let number = Int(upper, radix: 16) else { return upper }
        let hex = String(number, radix: 16, uppercase: true)
        return String(repeating: "0", count: 8 - hex.count) + hex + appleBase
    }

    /// `nil` for a service that has no kind (the accessory information, an unknown service).
    init?(serviceType: String) {
        guard let service = HomeKitServiceType(rawValue: Self.normalised(serviceType)) else { return nil }
        switch service {
        case .lightbulb: self = .light
        case .lockMechanism: self = .lock
        case .outlet: self = .outlet
        case .switch: self = .switcher
        case .thermostat, .heaterCooler: self = .thermostat
        case .contactSensor: self = .contactSensor
        case .humiditySensor: self = .humiditySensor
        case .lightSensor: self = .lightSensor
        case .motionSensor: self = .motionSensor
        case .statelessProgrammableSwitch: self = .button
        case .temperatureSensor: self = .temperatureSensor
        case .airQualitySensor: self = .airQualitySensor
        case .battery: self = .battery
        case .carbonDioxideSensor: self = .carbonDioxideSensor
        case .valve: self = .valve
        case .cameraRTPStreamManagement: self = .camera
        case .doorbell: self = .doorbell
        default: return nil
        }
    }

    /// The accessory information service: it describes the device and is no function.
    static func isAccessoryInformation(_ type: String) -> Bool {
        HomeKitServiceType(rawValue: normalised(type)) == .accessoryInformation
    }
}
