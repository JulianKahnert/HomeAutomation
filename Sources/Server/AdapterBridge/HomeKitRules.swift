//
//  HomeKitRules.swift
//  HomeAutomationServer
//

import HAHomeKitModels
import HAModels

/// The table that says which HomeKit characteristic type is which of our types. It is the one place that decides
/// whether a characteristic is a property: the service (and for a switch the bool format) it sits on has to be the
/// one the type belongs to, otherwise it is none.
///
/// A new row is a server deploy; the adapter does not change (ADR-012): the server's list of types to subscribe
/// follows the rows.
struct HomeKitRules: Sendable {
    struct Rule: Sendable {
        struct Outcome: Sendable {
            /// `nil`: on any service.
            var service: HomeKitServiceType?
            var requiresBoolFormat = false
            var type: CharacteristicsType
        }

        /// The HomeKit characteristic type as upper case UUID text.
        var characteristic: String
        var outcomes: [Outcome]

        init(_ characteristic: String, _ outcomes: [Outcome]) {
            self.characteristic = characteristic.uppercased()
            self.outcomes = outcomes
        }

        init(_ characteristic: HomeKitCharacteristicType, on service: HomeKitServiceType? = nil, _ type: CharacteristicsType, boolFormat: Bool = false) {
            self.init(characteristic.rawValue, [Outcome(service: service, requiresBoolFormat: boolFormat, type: type)])
        }

        func resolve(serviceType: String?, isBoolFormat: Bool) -> CharacteristicsType? {
            outcomes.first { outcome in
                (outcome.service.map { $0.rawValue == serviceType?.uppercased() } ?? true)
                    && (!outcome.requiresBoolFormat || isBoolFormat)
            }?.type
        }
    }

    private(set) var rules: [String: Rule]

    init(_ rules: [Rule]) {
        self.rules = Dictionary(rules.map { ($0.characteristic, $0) }) { _, new in new }
    }

    func rule(for characteristicType: String) -> Rule? {
        rules[characteristicType.uppercased()]
    }

    /// Our type for a characteristic on a service; `nil` for one that is unmapped or on the wrong service.
    func type(characteristic: String, serviceType: String?, isBoolFormat: Bool) -> CharacteristicsType? {
        rule(for: characteristic)?.resolve(serviceType: serviceType, isBoolFormat: isBoolFormat)
    }

    /// Whether a HomeKit service type is a Thermostat or HeaterCooler service, the service of a heating entity.
    static func isHeatingService(_ serviceType: String?) -> Bool {
        guard let serviceType = serviceType?.uppercased() else { return false }
        return serviceType == HomeKitServiceType.thermostat.rawValue || serviceType == HomeKitServiceType.heaterCooler.rawValue
    }

    /// The inventory with the type of every characteristic filled in. The adapter sends HomeKit as it is and maps
    /// nothing (ADR-012); the stored inventory and the directory built from it say what each characteristic is here.
    func classifying(_ inventory: HomeKitInventory) -> HomeKitInventory {
        var copy = inventory
        for homeIndex in copy.homes.indices {
            for roomIndex in copy.homes[homeIndex].rooms.indices {
                for accessoryIndex in copy.homes[homeIndex].rooms[roomIndex].accessories.indices {
                    for serviceIndex in copy.homes[homeIndex].rooms[roomIndex].accessories[accessoryIndex].services.indices {
                        let serviceType = copy.homes[homeIndex].rooms[roomIndex].accessories[accessoryIndex].services[serviceIndex].type
                        for characteristicIndex in copy.homes[homeIndex].rooms[roomIndex].accessories[accessoryIndex].services[serviceIndex].characteristics.indices {
                            let characteristic = copy.homes[homeIndex].rooms[roomIndex].accessories[accessoryIndex].services[serviceIndex].characteristics[characteristicIndex]
                            copy.homes[homeIndex].rooms[roomIndex].accessories[accessoryIndex].services[serviceIndex].characteristics[characteristicIndex].mappedType =
                                type(characteristic: characteristic.type, serviceType: serviceType, isBoolFormat: characteristic.format == "bool")
                        }
                    }
                }
            }
        }
        return copy
    }

    func removing(_ characteristic: HomeKitCharacteristicType) -> HomeKitRules {
        var copy = self
        copy.rules[characteristic.rawValue] = nil
        return copy
    }

    func adding(_ rule: Rule) -> HomeKitRules {
        var copy = self
        copy.rules[rule.characteristic] = rule
        return copy
    }

    /// The characteristic types the adapter subscribes to: the rows with a type that is notified, plus the two
    /// siblings a colour is made of (saturation, brightness).
    var subscribedTypes: [String] {
        var types = Set(rules.values.filter { rule in rule.outcomes.contains { $0.type.isSubscribed } }.map(\.characteristic))
        if rules.values.contains(where: { $0.outcomes.contains { $0.type == .color } && types.contains($0.characteristic) }) {
            types.insert(HomeKitCharacteristicType.saturation.rawValue)
            types.insert(HomeKitCharacteristicType.brightness.rawValue)
        }
        return types.sorted()
    }

    static let standard = HomeKitRules([
        Rule(.batteryLevel, on: .battery, .batterySensor),
        Rule(.contactState, on: .contactSensor, .contactSensor),
        Rule(.currentLightLevel, on: .lightSensor, .lightSensor),
        Rule(.motionDetected, on: .motionSensor, .motionSensor),
        Rule(.occupancyDetected, on: .occupancySensor, .motionSensor),
        Rule(.brightness, .brightness),
        Rule(.colorTemperature, .colorTemperature),
        Rule(.hue, .color),
        Rule(.powerState, .switcher, boolFormat: true),
        Rule(.targetLockMechanismState, on: .lockMechanism, .lock),
        Rule(.currentTemperature, .temperatureSensor),
        Rule(.currentRelativeHumidity, .relativeHumiditySensor),
        Rule(.carbonDioxideLevel, .carbonDioxideSensorId),
        Rule(.pm2_5Density, .pmDensitySensor),
        Rule(.airQuality, .airQualitySensor),
        Rule(.inUse, on: .valve, .valve),
        Rule(.active, on: .heaterCooler, .heating),
        // A HAP thermostat has the Thermostat service; a Matter one (Eve Thermo) the HeaterCooler service.
        Rule(.targetTemperature, on: .thermostat, .targetTemperature),
        Rule(.heatingThreshold, on: .heaterCooler, .targetTemperature),
        Rule(.targetHeatingCooling, on: .thermostat, .heatingMode),
        Rule(.targetHeaterCoolerState, on: .heaterCooler, .heatingMode),
        Rule(HomeKitVendorCharacteristicType.eveValvePosition.rawValue, [.init(service: nil, type: .valvePosition)])
    ])
}
