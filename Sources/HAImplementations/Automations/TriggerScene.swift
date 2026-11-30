//
//  TriggerScene.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 20.07.24.
//

import Foundation
import HAModels

public struct TriggerScene: Automatable {
    public var isActive = true
    public let name: String
    public let time: Time
    public let sceneName: String
    public init(_ name: String, at time: Time, sceneName: String) {
        self.name = name
        self.time = time
        self.sceneName = sceneName
    }

    public func shouldTrigger(with event: HomeEvent, using homeManager: HomeManagable) async throws -> Bool {
        return time.isEqual(event, home: FunctionQuery.all(in: self).first?.home)
    }

    public func execute(using homeManager: HomeManagable) async throws {
        log.info("Trigger scene: '\(sceneName)'")

        await homeManager.trigger(scene: sceneName)
    }
}
