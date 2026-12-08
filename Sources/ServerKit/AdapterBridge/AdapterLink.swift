//
//  AdapterLink.swift
//  HomeAutomationServer
//

import Adapter
import Distributed
import HAHomeKitModels
import HAModels
import Logging
import StarActorSystem

/// The link to the adapter behind the AdapterBridge: every call is one raw message of the adapter's command receiver.
struct AdapterLink: RawAdapting {
    let proxy: HomeKitCommandReceiver

    func write(_ writes: [RawWrite]) async throws {
        try await proxy.write(writes)
    }

    func addToScene(_ entry: RawSceneEntry) async throws {
        try await proxy.addToScene(entry)
    }

    func read(_ request: RawReadRequest) async throws -> RawValue? {
        try await proxy.read(request)
    }

    func setSubscriptions(_ list: SubscriptionList) async throws {
        try await proxy.setSubscriptions(list)
    }
}

// public distributed actor X: EntityAdapterable { }  // this crashes the 6.0.3 swift compiler on linux so we moved it to an extension
/// What `HomeManager` talks to instead of the adapter: the entities (rooms, names, properties) it knows are the
/// server's, so every call goes through the AdapterBridge, which turns it into raw messages. Only a scene is
/// triggered by name, which HomeKit knows.
distributed actor BridgedAdapter {
    typealias ActorSystem = StarActorSystem

    private let bridge: AdapterBridge
    private let proxy: HomeKitCommandReceiver

    init(actorSystem: ActorSystem, bridge: AdapterBridge, proxy: HomeKitCommandReceiver) {
        self.actorSystem = actorSystem
        self.bridge = bridge
        self.proxy = proxy
    }

    distributed func getAllEntitiesLive() async -> [EntityStorageItem] {
        do {
            return try await bridge.readAll()
        } catch {
            Logger(label: "BridgedAdapter").warning("Failed to read the live states", metadata: ["error": "\(error)"])
            return []
        }
    }

    distributed func perform(_ action: HomeManagableAction) async throws {
        try await bridge.perform(action)
    }

    distributed func trigger(scene sceneName: String) async throws {
        try await proxy.trigger(scene: sceneName)
    }

    distributed func read(kinds: [CharacteristicsType]) async throws -> [EntityStorageItem] {
        try await bridge.read(kinds: kinds)
    }

    distributed func listThermostats() async throws -> [Thermostat] {
        await bridge.thermostats
    }

    distributed func readThermostat(_ thermostat: Thermostat) async throws -> [EntityStorageItem] {
        try await bridge.read(thermostat)
    }
}

extension BridgedAdapter: EntityAdapterable {}
