//
//  DashboardCondition.swift
//  ControllerFeatures
//
//  The lines of the condition tile: the adapter link, the jobs that need attention, the configuration and the batteries
//

import Foundation
import HAModels
import ServerClient
import SwiftUI

struct DashboardCondition: Equatable, Identifiable {
    let id: String
    let text: String
    let symbolName: String
    let tint: Color

    /// Healthy jobs share one line; every job with a problem has its own.
    static func lines(status: ServerStatus?,
                      isUnreachable: Bool,
                      incompleteConfig: ConfigState?,
                      devices: [DeviceListItem],
                      batteryThreshold: Int) -> [DashboardCondition] {
        var lines: [DashboardCondition] = []
        if isUnreachable {
            lines.append(problem("server", String(localized: "Server unreachable", bundle: .module)))
        }
        if let status {
            lines.append(status.adapter.isConnected
                         ? fine("adapter", String(localized: "Adapter connected", bundle: .module))
                         : problem("adapter", String(localized: "Adapter disconnected", bundle: .module)))
            let failing = status.jobs.filter { $0.state != .ok && $0.state != .neverRun }
            if failing.isEmpty {
                lines.append(fine("jobs", String(localized: "All jobs OK", bundle: .module)))
            }
            lines += failing.map { DashboardCondition(id: "job/\($0.name)", text: $0.displayName, symbolName: $0.symbolName, tint: $0.tint) }
        }
        if let incompleteConfig {
            lines.append(warning("config", String(localized: "Configuration incomplete: \(incompleteConfig.skippedAutomations) automations not running", bundle: .module)))
        }
        if !devices.isEmpty {
            lines.append(batteries(devices, threshold: batteryThreshold))
        }
        return lines
    }

    private static func batteries(_ devices: [DeviceListItem], threshold: Int) -> DashboardCondition {
        let weak = devices.filter { BatteryRules.needsAttention($0, threshold: threshold) }.count
        switch weak {
        case 0: return fine("batteries", String(localized: "All batteries are fine", bundle: .module))
        case 1: return warning("batteries", String(localized: "1 battery weak", bundle: .module))
        default: return warning("batteries", String(localized: "\(weak) batteries weak", bundle: .module))
        }
    }

    private static func fine(_ id: String, _ text: String) -> DashboardCondition {
        DashboardCondition(id: id, text: text, symbolName: "checkmark.circle.fill", tint: .green)
    }

    private static func warning(_ id: String, _ text: String) -> DashboardCondition {
        DashboardCondition(id: id, text: text, symbolName: "exclamationmark.triangle.fill", tint: .orange)
    }

    private static func problem(_ id: String, _ text: String) -> DashboardCondition {
        DashboardCondition(id: id, text: text, symbolName: "xmark.octagon.fill", tint: .red)
    }
}
