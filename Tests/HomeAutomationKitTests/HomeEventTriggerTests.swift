//
//  HomeEventTriggerTests.swift
//  HomeAutomationKit
//

import Foundation
import HAModels
import Testing

struct HomeEventTriggerTests {
    @Test func changeNamesValueEntityAndPlace() {
        let entityId = testKey(placeId: "Hallway", name: "Eve Motion", characteristicsName: nil, characteristic: .motionSensor)

        let trigger = HomeEvent.change(entity: EntityStorageItem(key: entityId, motionDetected: true)).trigger

        #expect(trigger == AutomationTrigger(kind: .entityChange, key: entityId, summary: "Motion · Eve Motion (Hallway)"))
    }

    @Test func timeNamesTheSchedule() {
        let date = Date(timeIntervalSince1970: 0)

        let trigger = HomeEvent.time(date: date).trigger

        #expect(trigger.kind == .time)
        #expect(trigger.key == nil)
        #expect(trigger.summary == "Schedule \(date.formatted(date: .omitted, time: .shortened))")
    }

    @Test func sunriseAndSunset() {
        #expect(HomeEvent.sunrise(testHome).trigger == AutomationTrigger(kind: .sunrise, key: nil, summary: "Sunrise (Zuhause)"))
        #expect(HomeEvent.sunset(testHome).trigger == AutomationTrigger(kind: .sunset, key: nil, summary: "Sunset (Zuhause)"))
    }

    @Test func serverStartAndConfigDeployAreDistinctEvents() {
        #expect(HomeEvent.serverStarted.trigger == AutomationTrigger(kind: .serverStart, key: nil, summary: "Server started"))
        #expect(HomeEvent.configDeployed.trigger == AutomationTrigger(kind: .configDeploy, key: nil, summary: "Configuration deployed"))
        #expect(HomeEvent.serverStarted != HomeEvent.configDeployed)
    }
}
