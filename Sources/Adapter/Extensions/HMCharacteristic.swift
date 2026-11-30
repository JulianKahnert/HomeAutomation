//
//  HMCharacteristic.swift
//  Adapter
//
//  Created by Julian Kahnert on 21.07.24.
//

#if canImport(HomeKit)
import HAHomeKitModels
import HomeKit
import Logging

let homeKitLogger = Logger(label: "HomeKitExtensions")

extension HMCharacteristic: @retroactive Comparable {
    public static func < (lhs: HMCharacteristic, rhs: HMCharacteristic) -> Bool {
        if lhs.service?.accessory?.room?.name ?? "" != rhs.service?.accessory?.room?.name ?? "" {
            return lhs.service?.accessory?.room?.name ?? "" < rhs.service?.accessory?.room?.name ?? ""
        } else if lhs.service?.accessory?.name ?? "" != rhs.service?.accessory?.name ?? "" {
            return lhs.service?.accessory?.name ?? "" < rhs.service?.accessory?.name ?? ""
        } else if lhs.service?.name ?? "" != rhs.service?.name ?? "" {
            return lhs.service?.name ?? "" < rhs.service?.name ?? ""
        }

        return lhs.characteristicType < rhs.characteristicType
    }

    override open var description: String {
        "\(service?.name ?? ""): \(localizedDescription) (\(self.uniqueIdentifier.uuidString))"
    }

    var isReadable: Bool {
        return properties.contains(HMCharacteristicPropertyReadable)
    }

    var isNotifiable: Bool {
        return properties.contains(HMCharacteristicPropertySupportsEventNotification)
    }

    var isWritable: Bool {
        return properties.contains(HMCharacteristicPropertyWritable)
    }

    /// The address of the characteristic: the identifiers of its accessory, service and itself.
    var address: HomeKitAddress? {
        guard let service, let accessory = service.accessory else { return nil }
        return HomeKitAddress(accessory: accessory.uniqueIdentifier.uuidString,
                              service: service.uniqueIdentifier.uuidString,
                              characteristic: uniqueIdentifier.uuidString)
    }

    /// The characteristic as the raw report the adapter passes on, nothing filtered or interpreted.
    /// - Parameter readingFirst: `false` packs the value the characteristic already holds, e.g. the one a notification delivered.
    func rawReport(readingFirst: Bool = true) async -> RawReport? {
        let timestamp = Date() // since we have no better date when this changed, so we use this date here
        guard let address else {
            // The back-reference can be transiently nil while HomeKit re-builds its object graph.
            homeKitLogger.debug("Skipped characteristic without address", metadata: logMetadata)
            return nil
        }
        guard isReadable else {
            homeKitLogger.error("Characteristic is not readable", metadata: logMetadata)
            return nil
        }
        do {
            if readingFirst { try await readValue() }
            return RawReport(address: address, type: characteristicType, value: RawValue(homeKitValue: value), timestamp: timestamp)
        } catch {
            // this might occur when e.g. the IKEA hub or a device is not available
            homeKitLogger.warning("Error while getting characteristic data - \(self.service?.accessory?.room?.name ?? "")@\(self.service?.accessory?.name ?? "") - \(self)\n\(error)")
            return nil
        }
    }

    /// Room, accessory, service and characteristic, with their HomeKit type UUIDs, for log metadata.
    var logMetadata: Logger.Metadata {
        [
            "room": "\(service?.accessory?.room?.name ?? "")",
            "accessory": "\(service?.accessory?.name ?? "")",
            "service": "\(service?.name ?? "")",
            "serviceType": "\(service?.serviceType ?? "")",
            "characteristic": "\(localizedDescription)",
            "characteristicType": "\(characteristicType)",
            "characteristicId": "\(uniqueIdentifier.uuidString)"
        ]
    }

    /// One read of the value as text for the inventory; `nil` when the read fails.
    func inventoryValue() async -> String? {
        do {
            try await readValue()
            return value.map { "\($0)" }
        } catch {
            homeKitLogger.debug("Inventory value not read", metadata: logMetadata.merging(["error": "\(error)"]) { _, new in new })
            return nil
        }
    }

    /// The characteristic as an entry of the inventory. What it maps to is for the server to say.
    func inventory(value: String?) -> HomeKitInventory.Characteristic {
        HomeKitInventory.Characteristic(
            type: characteristicType,
            typeDescription: localizedDescription,
            isReadable: isReadable,
            isNotifiable: isNotifiable,
            isWritable: isWritable,
            value: value,
            uniqueIdentifier: uniqueIdentifier.uuidString,
            format: metadata?.format,
            units: metadata?.units,
            minimumValue: metadata?.minimumValue?.doubleValue,
            maximumValue: metadata?.maximumValue?.doubleValue,
            stepValue: metadata?.stepValue?.doubleValue
        )
    }
}
#endif
