//
//  RestartSystem.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 20.07.24.
//

import Foundation
import HAModels

public struct RestartSystem: Automatable {
    public var isActive = true
    public let name: String
    public let time: Time

    public init(_ name: String, at time: Time) {
        self.name = name
        self.time = time
    }

    public func shouldTrigger(with event: HomeEvent, using homeManager: HomeManagable) async throws -> Bool {
        return time.isEqual(event, home: FunctionQuery.all(in: self).first?.home)
    }

    public func execute(using homeManager: HomeManagable) async throws {
        log.debug("Shutting system down - it should be restarted by LaunchD")
        exit(1)
    }
}
