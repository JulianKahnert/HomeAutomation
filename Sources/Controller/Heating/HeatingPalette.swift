//
//  HeatingPalette.swift
//  ControllerFeatures
//
//  One colour rule for Δ: blue too cold, grey in the comfort band, orange too warm
//

import HAModels
import SwiftUI

enum HeatingPalette {
    /// Bars run off the end beyond ±3 K.
    static let barScale = 3.0

    static func color(_ comfort: HeatingComfort, scheme: ColorScheme) -> Color {
        switch comfort {
        case .tooCold: return .blue
        case .ok: return .gray
        // Dark mode: a peach tone instead of a brown orange; tune against real data.
        case .tooWarm: return scheme == .dark ? Color(red: 1.0, green: 0.62, blue: 0.4) : .orange
        }
    }

    static func color(forDelta delta: Double, scheme: ColorScheme) -> Color {
        color(HeatingComfort(delta: delta), scheme: scheme)
    }

    /// The soft grey of the actual-value line.
    static func istLine(scheme: ColorScheme) -> Color {
        Color(white: scheme == .dark ? 0.68 : 0.38)
    }

    /// The colour of a thermometer's line and key dot, stable per index in `HeatingRoomDetail.thermometers`. Blue, orange
    /// and green are left to the gap and the valves; dark mode takes lighter tones.
    static func thermometer(_ index: Int, scheme: ColorScheme) -> Color {
        let light: [(Double, Double, Double)] = [(0.0, 0.6, 0.62), (0.58, 0.35, 0.82), (0.85, 0.28, 0.5), (0.55, 0.42, 0.25), (0.3, 0.35, 0.8), (0.6, 0.6, 0.1)]
        let dark: [(Double, Double, Double)] = [(0.35, 0.82, 0.84), (0.75, 0.6, 1.0), (1.0, 0.5, 0.7), (0.82, 0.65, 0.45), (0.55, 0.62, 1.0), (0.88, 0.85, 0.35)]
        let tone = (scheme == .dark ? dark : light)[index % light.count]
        return Color(red: tone.0, green: tone.1, blue: tone.2)
    }

    /// The neutral grey of a selection: the pill on a room name, the range segment.
    static let softFill = Color.secondary.opacity(0.14)

    /// The selected segment of the range switch: a step above the soft track.
    static let selectedSegment = Color.secondary.opacity(0.24)

    /// The band of a stretch in which a window (grey) or the fireplace (orange) switched the radiators off;
    /// stronger in dark mode, where a weak tint disappears on the card.
    static func offFill(_ source: HeatingEventSource, scheme: ColorScheme) -> Color {
        source == .fireplace
            ? Color.orange.opacity(scheme == .dark ? 0.3 : 0.2)
            : Color.gray.opacity(scheme == .dark ? 0.38 : 0.24)
    }

    /// The filled area of a radiator's valve chart: green, the first radiator the strongest.
    static func valveFill(radiator: Int) -> Color {
        Color.green.opacity(radiator == 0 ? 0.35 : 0.2)
    }

    static var card: Color {
        #if canImport(UIKit)
        Color(.secondarySystemGroupedBackground)
        #else
        Color(nsColor: .controlBackgroundColor)
        #endif
    }

    /// Behind the cards: the grouped background, so the cards stand out in light and dark mode alike.
    static var screen: Color {
        #if canImport(UIKit)
        Color(.systemGroupedBackground)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }
}
