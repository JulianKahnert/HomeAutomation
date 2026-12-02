//
//  SwitchDevice.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 12.02.25.
//

import Shared

open class SwitchDevice: Codable, @unchecked Sendable, Log {
    public let switchQuery: FunctionQuery
    public let brightnessQuery: FunctionQuery?
    public let colorTemperatureQuery: FunctionQuery?
    public let rgbQuery: FunctionQuery?

    /// Set to `true` for devices using HomeKit Adaptive Lighting
    /// to prevent manual color temperature adjustments.
    /// Default: false
    public let skipColorTemperature: Bool

    public init(switchQuery: FunctionQuery, brightnessQuery: FunctionQuery?, colorTemperatureQuery: FunctionQuery?, rgbQuery: FunctionQuery?, skipColorTemperature: Bool = false) {
        self.switchQuery = switchQuery
        self.brightnessQuery = brightnessQuery
        self.colorTemperatureQuery = colorTemperatureQuery
        self.rgbQuery = rgbQuery
        self.skipColorTemperature = skipColorTemperature
    }

    /// Returns true if this device supports color temperature adjustment
    /// either through a native colorTemperature characteristic or via RGB color control
    public var hasColorTemperatureSupport: Bool {
        !skipColorTemperature && (colorTemperatureQuery != nil || rgbQuery != nil)
    }

    public func turnOn(with homeManager: HomeManagable) async {
        await homeManager.perform(.turnOn(switchQuery))
    }

    public func turnOff(with homeManager: HomeManagable) async {
        await homeManager.perform(.turnOff(switchQuery))
    }

    /// Brightness in percent normalized to 0...1 (dark ... bright)
    public func setBrightness(to value: Float, with homeManager: HomeManagable) async {
        guard let brightnessQuery else { return }
        await homeManager.perform(.setBrightness(brightnessQuery, value))
    }

    /// Color temperature normalized to 0...1 (warm ... white)
    public func setColorTemperature(to value: Float, with homeManager: any HomeManagable) async {
        guard !skipColorTemperature else {
            log.debug("Skipping color temperature (Adaptive Lighting)", metadata: ["device": "\(switchQuery)"])
            return
        }

        assert((0...1).contains(value))

        guard hasColorTemperatureSupport else {
            log.warning("setColorTemperature called on device without support", metadata: ["device": "\(switchQuery)"])
            return
        }

        if let colorTemperatureQuery {
            await homeManager.perform(.setColorTemperature(colorTemperatureQuery, value))
        } else if let rgbQuery {
            let rgb = componentsForColorTemperature(normalzied: value)
            await homeManager.perform(.setRGB(rgbQuery, rgb: rgb))
        }
    }

    /// Color of this light
    public func setColor(to rgb: RGB, with homeManager: any HomeManagable) async {
        guard let rgbQuery else { return }
        await homeManager.perform(.setRGB(rgbQuery, rgb: rgb))
    }

}
