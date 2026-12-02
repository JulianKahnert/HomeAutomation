//
//  SwitchDeviceTests.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 06.12.25.
//

import Foundation
@testable import HAModels
import Testing

struct SwitchDeviceTests {

    @Test("Test default skipColorTemperature is false")
    func defaultSkipColorTemperature() throws {
        let device = SwitchDevice(
            switchQuery: FunctionQuery(home: "home", room: "room", kind: .switcher, device: "light"),
            brightnessQuery: nil,
            colorTemperatureQuery: FunctionQuery(home: "home", room: "room", kind: .colorTemperature, device: "light"),
            rgbQuery: nil
        )

        #expect(device.skipColorTemperature == false)
    }

    @Test("Test hasColorTemperatureSupport with colorTemperatureQuery and skip disabled")
    func hasColorTemperatureSupportWithColorTempId() throws {
        let device = SwitchDevice(
            switchQuery: FunctionQuery(home: "home", room: "room", kind: .switcher, device: "light"),
            brightnessQuery: nil,
            colorTemperatureQuery: FunctionQuery(home: "home", room: "room", kind: .colorTemperature, device: "light"),
            rgbQuery: nil
        )

        #expect(device.hasColorTemperatureSupport == true)
    }

    @Test("Test hasColorTemperatureSupport with rgbQuery and skip disabled")
    func hasColorTemperatureSupportWithRgbId() throws {
        let device = SwitchDevice(
            switchQuery: FunctionQuery(home: "home", room: "room", kind: .switcher, device: "light"),
            brightnessQuery: nil,
            colorTemperatureQuery: nil,
            rgbQuery: FunctionQuery(home: "home", room: "room", kind: .color, device: "light")
        )

        #expect(device.hasColorTemperatureSupport == true)
    }

    @Test("Test hasColorTemperatureSupport returns false when skip enabled")
    func hasColorTemperatureSupportWithSkipEnabled() throws {
        let device = SwitchDevice(
            switchQuery: FunctionQuery(home: "home", room: "room", kind: .switcher, device: "light"),
            brightnessQuery: nil,
            colorTemperatureQuery: FunctionQuery(home: "home", room: "room", kind: .colorTemperature, device: "light"),
            rgbQuery: nil,
            skipColorTemperature: true
        )

        #expect(device.skipColorTemperature == true)
        #expect(device.hasColorTemperatureSupport == false)
    }

    @Test("Test hasColorTemperatureSupport returns false when no color support available")
    func hasColorTemperatureSupportWithNoSupport() throws {
        let device = SwitchDevice(
            switchQuery: FunctionQuery(home: "home", room: "room", kind: .switcher, device: "light"),
            brightnessQuery: nil,
            colorTemperatureQuery: nil,
            rgbQuery: nil
        )

        #expect(device.hasColorTemperatureSupport == false)
    }

    @Test("Test setColorTemperature is skipped when skipColorTemperature is true")
    func setColorTemperatureSkippedWhenFlagEnabled() async throws {
        let device = SwitchDevice(
            switchQuery: FunctionQuery(home: "home", room: "room", kind: .switcher, device: "light"),
            brightnessQuery: nil,
            colorTemperatureQuery: FunctionQuery(home: "home", room: "room", kind: .colorTemperature, device: "light"),
            rgbQuery: nil,
            skipColorTemperature: true
        )

        let mockAdapter = await MockHomeAdapter()
        await mockAdapter.register(device)

        // Call setColorTemperature - should be skipped
        await device.setColorTemperature(to: 0.5, with: mockAdapter)

        // Verify no setColorTemperature action was performed
        let traceMap = await mockAdapter.getSortedTraceMap()
        #expect(traceMap.contains { $0.contains("setColorTemperature") } == false)
    }

    @Test("Test setColorTemperature works normally when skip is false")
    func setColorTemperatureWorksWhenSkipDisabled() async throws {
        let device = SwitchDevice(
            switchQuery: FunctionQuery(home: "home", room: "room", kind: .switcher, device: "light"),
            brightnessQuery: nil,
            colorTemperatureQuery: FunctionQuery(home: "home", room: "room", kind: .colorTemperature, device: "light"),
            rgbQuery: nil
        )

        let mockAdapter = await MockHomeAdapter()
        await mockAdapter.register(device)

        // Call setColorTemperature - should work normally
        await device.setColorTemperature(to: 0.5, with: mockAdapter)

        // Verify setColorTemperature action was performed
        let traceMap = await mockAdapter.getSortedTraceMap()
        #expect(traceMap.contains("action.setColorTemperature: 1"))
    }

    @Test("Test setColorTemperature with RGB fallback when skip is false")
    func setColorTemperatureWithRgbFallback() async throws {
        let device = SwitchDevice(
            switchQuery: FunctionQuery(home: "home", room: "room", kind: .switcher, device: "light"),
            brightnessQuery: nil,
            colorTemperatureQuery: nil,
            rgbQuery: FunctionQuery(home: "home", room: "room", kind: .color, device: "light")
        )

        let mockAdapter = await MockHomeAdapter()
        await mockAdapter.register(device)

        // Call setColorTemperature - should use RGB fallback
        await device.setColorTemperature(to: 0.5, with: mockAdapter)

        // Verify setRGB action was performed (fallback)
        let traceMap = await mockAdapter.getSortedTraceMap()
        #expect(traceMap.contains("action.setRGB: 1"))
    }

    @Test("Test setColorTemperature with RGB fallback skipped when flag enabled")
    func setColorTemperatureRgbFallbackSkipped() async throws {
        let device = SwitchDevice(
            switchQuery: FunctionQuery(home: "home", room: "room", kind: .switcher, device: "light"),
            brightnessQuery: nil,
            colorTemperatureQuery: nil,
            rgbQuery: FunctionQuery(home: "home", room: "room", kind: .color, device: "light"),
            skipColorTemperature: true
        )

        let mockAdapter = await MockHomeAdapter()
        await mockAdapter.register(device)

        // Call setColorTemperature - should be skipped even with RGB available
        await device.setColorTemperature(to: 0.5, with: mockAdapter)

        // Verify no RGB action was performed
        let traceMap = await mockAdapter.getSortedTraceMap()
        #expect(traceMap.contains { $0.contains("setRGB") } == false)
    }
}
