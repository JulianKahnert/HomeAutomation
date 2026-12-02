//
//  DevicePreviewData.swift
//  ControllerFeatures
//

import Foundation
import HAModels

/// Devices for previews and snapshots; invented rooms.
enum DevicePreviewData {
    private static func previewUUID(_ string: String) -> UUID {
        guard let uuid = UUID(uuidString: string) else { preconditionFailure("Not a UUID: \(string)") }
        return uuid
    }

    static let home = previewUUID("00000000-0000-0000-0000-0000000000A0")

    private static func device(_ number: Int,
                               _ name: String,
                               room: String?,
                               zones: [String],
                               category: String = "Sensor",
                               level: Int?,
                               hasBattery: Bool = true,
                               reachable: Bool = true,
                               lastSeen: Date? = nil) -> DeviceListItem {
        DeviceListItem(id: previewUUID("00000000-0000-0000-0000-0000000001\(String(format: "%02d", number))"),
                       name: name,
                       category: category,
                       functionKinds: hasBattery ? ["battery"] : [],
                       homeId: home,
                       homeName: "Zuhause",
                       roomId: nil,
                       roomName: room,
                       zoneNames: zones,
                       hasBattery: hasBattery,
                       batteryLevel: level,
                       isReachable: reachable,
                       lastSeen: lastSeen ?? (hasBattery && level != nil ? Date() : nil))
    }

    static let devices: [DeviceListItem] = [
        device(1, "Eve Motion", room: "Flur", zones: ["EG", "OG"], category: "Motion Sensor", level: 12),
        device(2,
        "Rauchmelder",
        room: "Bad",
        zones: ["EG"],
        category: "Smoke Sensor",
        level: 7,
        reachable: false,
               lastSeen: Date().addingTimeInterval(-3 * 86_400)),
        device(3, "Fenster Kontakt", room: "Bad", zones: ["EG"], category: "Contact Sensor", level: 64),
        device(4, "Neuer Melder", room: "Küche", zones: ["EG"], category: "Sensor", level: nil, reachable: false),
        device(5, "Deckenlicht", room: "Küche", zones: ["EG"], category: "Light", level: nil, hasBattery: false),
        device(6, "Thermostat", room: "Garage", zones: [], category: "Thermostat", level: 91)
    ]

    static func detail(_ id: UUID) -> DeviceDetail {
        let device = devices.first { $0.id == id } ?? devices[0]
        let battery = previewUUID("00000000-0000-0000-0000-000000000201")
        let motion = previewUUID("00000000-0000-0000-0000-000000000202")
        let now = Date()
        return DeviceDetail(
            device: device,
            properties: [
                DeviceProperty(functionId: battery,
                               functionName: "Battery",
                               functionKind: "battery",
                               valueKind: "batterySensor",
                               value: .number(Double(device.batteryLevel ?? 0)),
                               timestamp: now),
                DeviceProperty(functionId: motion,
                functionName: "Motion",
                functionKind: "motionSensor",
                valueKind: "motionSensor",
                               value: .bool(false),
                               timestamp: now)
            ],
            placements: [DevicePlacementInfo(roomId: UUID(), roomName: device.roomName ?? "Room", from: now.addingTimeInterval(-200 * 86_400), until: nil)]
        )
    }
}
