//
//  HomeKitCommandReceiver.swift
//  Shared
//
//  Created by Julian Kahnert on 31.01.25.
//

import Distributed
import HAHomeKitModels
import Logging
import Shared
import StarActorSystem

// public distributed actor HomeKitCommandReceiver: EntityAdapterable {  // this crashes the 6.0.3 swift compiler on linux so we moved it to an extension
/// Receiver of HomeKit commands
///
/// This should be instantiated on the HomeKitAdapter. Everything it takes and answers is raw (ADR-012): HomeKit
/// addresses and packed values. The server's AdapterBridge decides what they mean.
public distributed actor HomeKitCommandReceiver {
    public typealias ActorSystem = StarActorSystem
    private let log = Logger(label: "HomeKitCommandReceiver")
    private let adapter: any HomeKitAdapterable

    public init(actorSystem: ActorSystem, adapter: any HomeKitAdapterable) {
        self.actorSystem = actorSystem
        self.adapter = adapter
    }

    public distributed func homeKitInventory() async -> HomeKitInventory {
        log.info("homeKitInventory() — received remote call")
        let start = ContinuousClock.now
        let inventory = await adapter.homeKitInventory()
        log.info("homeKitInventory() — returning", metadata: ["summary": "\(inventory.summary)", "duration": "\(start.duration(to: .now))"])
        return inventory
    }

    /// Writes characteristics by their address; the values are converted by the server already.
    public distributed func write(_ writes: [RawWrite]) async throws {
        do {
            try await adapter.write(writes)
        } catch {
            log.error("write(_:) — failed", metadata: ["writes": "\(writes.count)", "error": "\(error)"])
            throw error
        }
    }

    /// Puts a write into a scene and creates the scene when it does not exist.
    public distributed func addToScene(_ entry: RawSceneEntry) async throws {
        do {
            try await adapter.addToScene(entry)
        } catch {
            log.error("addToScene(_:) — failed", metadata: ["scene": "\(entry.sceneName)", "error": "\(error)"])
            throw error
        }
    }

    /// Reads one HomeKit characteristic or one Matter attribute and answers the raw value.
    public distributed func read(_ request: RawReadRequest) async throws -> RawValue? {
        try await adapter.read(request)
    }

    /// Replaces the list of characteristic types to subscribe to; the adapter keeps it for its next start.
    public distributed func setSubscriptions(_ list: SubscriptionList) async throws {
        log.info("setSubscriptions(_:)", metadata: ["types": "\(list.types.count)"])
        try await adapter.setSubscriptions(list)
    }

    public distributed func trigger(scene sceneName: String) async throws {
        log.info("trigger(scene:) — received remote call", metadata: ["scene": "\(sceneName)"])
        let start = ContinuousClock.now
        do {
            try await adapter.trigger(scene: sceneName)
            let duration = start.duration(to: .now)
            log.info("trigger(scene:) — completed", metadata: ["scene": "\(sceneName)", "duration": "\(duration)"])
        } catch {
            let duration = start.duration(to: .now)
            log.error("trigger(scene:) — failed", metadata: ["scene": "\(sceneName)", "duration": "\(duration)", "error": "\(error)"])
            throw error
        }
    }
}
