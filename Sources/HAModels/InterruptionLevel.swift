//
//  InterruptionLevel.swift
//  HAModels
//

/// How hard a push tries to reach the user (the APNs `interruption-level`). There is no critical level: it needs an Apple
/// entitlement the Controller app does not have, and would bypass the mute switch.
public enum InterruptionLevel: String, Codable, Sendable, CaseIterable {
    /// Silent, held back by Focus and Do Not Disturb, does not wake the screen.
    case passive
    /// The default: sound unless the phone is muted, held back by Focus and Do Not Disturb.
    case active
    /// Breaks through Focus and Do Not Disturb with sound and stays on the lock screen longer; still respects the mute switch.
    case timeSensitive
}
