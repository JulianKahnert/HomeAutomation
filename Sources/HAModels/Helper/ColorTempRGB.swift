//
//  ColorTempRGB.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 28.07.24.
//

import Foundation

public struct RGB: Sendable, Hashable, Codable, Equatable {
    public let red: Float
    public let green: Float
    public let blue: Float

    public init(red: Float, green: Float, blue: Float) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// Returns the hue component (0-360°) of this RGB color
    public var hue: Float {
        hsv(from: self).h
    }
}

public func componentsForColorTemperature(normalzied value: Float) -> RGB {
    let range: ClosedRange<Float> = 2000...4000
    let kelvin = (range.upperBound - range.lowerBound) * value + range.lowerBound

    return componentsForColorTemperature(temperatureInKelvin: kelvin)
}

/// Algorithm taken from Tanner Helland's post: http://www.tannerhelland.com/4435/convert-temperature-rgb-algorithm-code/
///
/// Source: https://github.com/davidf2281/ColorTempToRGB
public func componentsForColorTemperature(temperatureInKelvin: Float) -> RGB {
    let percentKelvin = temperatureInKelvin / 100
    let red, green, blue: Float

    red = clamp(percentKelvin <= 66 ? 255 : (329.698727446 * pow(percentKelvin - 60, -0.1332047592)))
    green = clamp(percentKelvin <= 66 ? (99.4708025861 * log(percentKelvin) - 161.1195681661) : 288.1221695283 * pow(percentKelvin - 60, -0.0755148492))
    blue = clamp(percentKelvin >= 66 ? 255 : (percentKelvin <= 19 ? 0 : 138.5177312231 * log(percentKelvin - 10) - 305.0447927307))

    return RGB(red: red / 255, green: green / 255, blue: blue / 255)

    func clamp(_ value: Float) -> Float {
        return value > 255 ? 255 : (value < 0 ? 0 : value)
    }
}

public func hsv(from rgb: RGB) -> (h: Float, s: Float, v: Float) {
    let red = rgb.red
    let green = rgb.green
    let blue = rgb.blue

    let min = red < green ? (red < blue ? red : blue) : (green < blue ? green : blue)
    let max = red > green ? (red > blue ? red : blue) : (green > blue ? green : blue)

    let value = max
    let delta = max - min

    guard delta > 0.00001 else { return (h: 0, s: 0, v: max) }
    guard max > 0 else { return (h: -1, s: 0, v: value) } // Undefined, achromatic grey
    let saturation = delta / max

    let hueOf: (Float, Float) -> Float = { max, delta -> Float in
        if red == max { return (green - blue) / delta } // between yellow & magenta
        else if green == max { return 2 + (blue - red) / delta } // between cyan & yellow
        else { return 4 + (red - green) / delta } // between magenta & cyan
    }

    let hue = hueOf(max, delta) * 60 // In degrees

    return (h: (hue < 0 ? hue + 360 : hue), s: saturation, v: value)
}

/// Converts HSV color space to RGB
/// - Parameters:
///   - hue: Hue value (0...1), representing 0-360 degrees normalized
///   - saturation: Saturation value (0...1)
///   - value: Value/Brightness (0...1)
/// - Returns: RGB color with components in 0...1 range
public func rgb(h hue: Float, s saturation: Float, v value: Float) -> RGB {
    let sector = Int(hue * 6)
    let fraction = hue * 6 - Float(sector)
    let low = value * (1 - saturation)
    let falling = value * (1 - fraction * saturation)
    let rising = value * (1 - (1 - fraction) * saturation)

    let (red, green, blue): (Float, Float, Float)
    switch sector {
    case 0: (red, green, blue) = (value, rising, low)
    case 1: (red, green, blue) = (falling, value, low)
    case 2: (red, green, blue) = (low, value, rising)
    case 3: (red, green, blue) = (low, falling, value)
    case 4: (red, green, blue) = (rising, low, value)
    default: (red, green, blue) = (value, low, falling)
    }

    return RGB(red: red, green: green, blue: blue)
}
