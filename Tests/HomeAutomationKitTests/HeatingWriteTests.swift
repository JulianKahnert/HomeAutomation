//
//  HeatingWriteTests.swift
//  HomeAutomationKit
//

import Foundation
import HAModels
import Testing

struct HeatingWriteTests {
    private let radiator = testKey(placeId: "Kitchen", name: "Radiator", characteristicsName: nil, characteristic: .targetTemperature)

    @Test("A target temperature command reads as its reason and written value")
    func targetWrite() {
        let write = ActionLogItem(action: .setTargetTemperature(radiator, celsius: 21), reason: .plan)

        #expect(write.isExecutedHeatingWrite)
        #expect(write.reason == .plan)
        #expect(write.targetTemperatureInC == 21)
        #expect(write.isActive == nil)
        #expect(write.function == radiator.function)
    }

    @Test("An off command reads as the active flag")
    func offWrite() {
        let write = ActionLogItem(action: .setHeating(radiator, active: false), reason: .window)

        #expect(write.isActive == false)
        #expect(write.targetTemperatureInC == nil)
    }

    @Test("Other commands, cache hits and commands without a reason are no heating writes")
    func otherActions() {
        let switcher = testKey(placeId: "Kitchen", name: "Light", characteristicsName: nil, characteristic: .switcher)
        #expect(!ActionLogItem(action: .turnOn(switcher), reason: .system).isExecutedHeatingWrite)
        #expect(!ActionLogItem(action: .setHeating(radiator, active: true), status: .cacheHit, reason: .plan).isExecutedHeatingWrite)
        #expect(!ActionLogItem(action: .setHeating(radiator, active: true)).isExecutedHeatingWrite)
    }
}

struct ActionLogItemCompatibilityTests {
    @Test("An entry written before the reason existed still loads, without a reason")
    func oldEntryLoads() throws {
        // an entry as stored before the reason existed: no `reason`, no `value`
        let radiator = testKey(placeId: "Kitchen", name: "Radiator", characteristicsName: nil, characteristic: .heating)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(ActionLogItem(action: .setHeating(radiator, active: true)))) as? [String: Any])
        object["reason"] = nil
        object["value"] = nil
        let json = try JSONSerialization.data(withJSONObject: object)
        let item = try JSONDecoder().decode(ActionLogItem.self, from: json)

        #expect(item.reason == nil)
        #expect(item.actionName == "setHeating")
    }

    @Test("An entry with a reason round-trips")
    func newEntryRoundTrips() throws {
        let radiator = testKey(placeId: "Kitchen", name: "Radiator", characteristicsName: nil, characteristic: .targetTemperature)
        let item = ActionLogItem(action: .setTargetTemperature(radiator, celsius: 20), reason: .plan)

        let decoded = try JSONDecoder().decode(ActionLogItem.self, from: JSONEncoder().encode(item))

        #expect(decoded.reason == .plan)
        #expect(decoded.targetTemperatureInC == 20)
    }
}
