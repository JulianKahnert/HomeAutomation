//
//  UpsertScene.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 20.07.24.
//

import Foundation
import HAModels

public struct UpsertScene: Automatable {
    public enum Mode: Codable, Sendable {
        case allOn, allOff, goodNight
    }

    public var isActive = true
    public let name: String
    public let time: Time

    public let sceneName: String
    public let mode: Mode
    public let skippedServiceNames: Set<String>

    public init(_ name: String, at time: Time, sceneName: String, mode: Mode, skippedServiceNames: Set<String>) {
        self.name = name
        self.time = time
        self.sceneName = sceneName
        self.mode = mode
        self.skippedServiceNames = skippedServiceNames
    }

    public func shouldTrigger(with event: HomeEvent, using homeManager: HomeManagable) async throws -> Bool {
        return time.isEqual(event, home: FunctionQuery.all(in: self).first?.home)
    }

    public func execute(using homeManager: HomeManagable) async throws {
        log.debug("Update all scenes")
        var entities = try await homeManager.getAllEntitiesLive()
        var kept: [EntityStorageItem] = []
        for entity in entities {
            // the name of the accessory the property stands at now
            if let device = await homeManager.place(of: entity.key)?.device, skippedServiceNames.contains(device.name) { continue }
            kept.append(entity)
        }
        entities = kept

        switch mode {
        case .goodNight:
            for entity in entities where entity.isDeviceOn != nil {
                await homeManager.perform(.addEntityToScene(entity.key, sceneName: sceneName, targetValue: .off))

// We skip locks, because we receive this error when we include a lock in the automation, so we skip "  Error Domain=HMErrorDomain Code=82 "Operation requires device to be unlocked."
//                } else if entity.isDoorLocked != nil {
//                    await homeManager.perform(.addEntityToScene(entity.key, sceneName: sceneName, targetValue: .lockDoor))

// We don't want to change any heating settings
//                } else if entity.isHeaterActive != nil {
//                    // turn on all heaters after they might be turned of for the fire place
//                    await homeManager.perform(.addEntityToScene(entity.key, sceneName: Self.sceneNameGoodNight, targetValue: .on))
            }

        case .allOn:
            for entity in entities where entity.isDeviceOn != nil {
                await homeManager.perform(.addEntityToScene(entity.key, sceneName: sceneName, targetValue: .on))
            }

        case .allOff:
            for entity in entities where entity.isDeviceOn != nil {
                await homeManager.perform(.addEntityToScene(entity.key, sceneName: sceneName, targetValue: .off))
            }
        }
    }
}
