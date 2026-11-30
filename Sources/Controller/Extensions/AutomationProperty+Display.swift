//
//  AutomationProperty+Display.swift
//  Controller
//

import HAModels

extension AutomationProperty {
    /// "Eve Motion (Arbeitszimmer)": the room disambiguates devices in lists that span rooms.
    var displayName: String {
        "\(deviceName) (\(roomName))"
    }

    /// "Motion Sensor (Arbeitszimmer)"
    var kindInRoom: String {
        "\(CharacteristicsType(rawValue: valueKind)?.displayName ?? valueKind) (\(roomName))"
    }
}
