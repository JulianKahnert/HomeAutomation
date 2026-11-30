//
//  HomeKitAdapter.swift
//
//
//  Created by Julian Kahnert on 03.07.24.
//

import HAHomeKitModels

/// What the adapter does for the server, all of it raw (ADR-012): it lists, reads, writes and subscribes by
/// HomeKit addresses and passes values on as they are. What they mean is for the server's AdapterBridge.
public protocol HomeKitAdapterable: Sendable {
    /// Writes characteristics by their address, one after the other.
    func write(_ writes: [RawWrite]) async throws
    /// Puts a write into a scene and creates the scene when it does not exist.
    func addToScene(_ entry: RawSceneEntry) async throws
    /// Reads a HomeKit characteristic or a Matter attribute; `nil` when it holds no value.
    func read(_ request: RawReadRequest) async throws -> RawValue?
    /// Replaces the list of characteristic types to subscribe to and keeps it for the next start.
    func setSubscriptions(_ list: SubscriptionList) async throws
    func trigger(scene sceneName: String) async throws

    /// Everything HomeKit knows, see `HomeKitInventory`. Values are best-effort and bounded in time.
    func homeKitInventory() async -> HomeKitInventory
}

#if canImport(HomeKit)
import Foundation
import HAModels
import HomeKit
import Logging
import Shared

public final class HomeKitAdapter: HomeKitAdapterable {
    private let log = Logger(label: "HomeKitAdapter")
    private let homeKitHomeManager: HomeKitHomeManager

    /// One element whenever the homes changed in a way the inventory shows (a room change, an added or removed
    /// accessory): the server pulls the inventory then.
    public var inventoryChanges: AsyncStream<Void> { homeKitHomeManager.inventoryChanges }

    public init(reportStream: AsyncStream<RawReport>,
                reportStreamContinuation: AsyncStream<RawReport>.Continuation,
                subscriptions: SubscribedTypesStore = SubscribedTypesStore()) {
        self.homeKitHomeManager = HomeKitHomeManager(reportStream: reportStream,
                                                     reportStreamContinuation: reportStreamContinuation,
                                                     subscriptions: subscriptions)
    }

    /// Re-yields the full current state of the subscribed characteristics onto the report stream.
    ///
    /// Used after a (re)connect to the server so it never misses state changes
    /// that happened while the link was down. Reuses the existing full-refresh
    /// path, which also re-checks characteristic subscriptions — undelayed, but
    /// serialized against a refresh that is already running.
    public func pushFullState() async {
        log.info("pushFullState() — re-yielding full state after (re)connect")
        await homeKitHomeManager.updateEntitiesNow()
    }

    public func homeKitInventory() async -> HomeKitInventory {
        await homeKitHomeManager.inventory()
    }

    public func setSubscriptions(_ list: SubscriptionList) async throws {
        await homeKitHomeManager.setSubscriptions(list)
    }

    public func read(_ request: RawReadRequest) async throws -> RawValue? {
        switch request {
        case .characteristic(let address):
            let characteristic = try await characteristic(address.characteristic)
            try await characteristic.readValue()
            return RawValue(homeKitValue: characteristic.value)
        case .matterAttribute(let address):
            #if canImport(Matter)
            return try await MatterAttributeReader().read(address, homes: await homeKitHomeManager.getHomes())
            #else
            throw OptionalError.notFound
            #endif
        }
    }

    public func write(_ writes: [RawWrite]) async throws {
        do {
            for write in writes {
                try await perform(write)
            }
        } catch {
            await homeKitHomeManager.handleCommandFailure(error)
            throw error
        }
    }

    private func perform(_ write: RawWrite) async throws {
        let characteristic = try await characteristic(write.characteristic)
        log.info("Write to characteristic", metadata: ["value": "\(write.value)", "characteristic": "\(characteristic)"])
        let newValue = write.value.homeKitValue

        do {
            try await characteristic.writeValue(newValue)
        } catch {
            try await characteristic.readValue()

            // rethrow the error, if the write did not set the correct value
            guard let value = characteristic.value as? NSNumber,
                  let newNumber = newValue as? NSNumber,
                  value == newNumber else {
                log.error("Failed to set the correct value")
                throw error
            }

            log.warning("An error was thrown, but the value is correct", metadata: ["error": "\(error)"])
        }
    }

    public func addToScene(_ entry: RawSceneEntry) async throws {
        do {
            try await addToSceneUnchecked(entry)
        } catch {
            await homeKitHomeManager.handleCommandFailure(error)
            throw error
        }
    }

    private func addToSceneUnchecked(_ entry: RawSceneEntry) async throws {
        let characteristic = try await characteristic(entry.characteristic)
        guard let home = characteristic.service?.accessory?.home else {
            log.error("Failed to get home for characteristic")
            throw OptionalError.notFound
        }
        guard let target = entry.value.homeKitValue as? NSNumber else {
            log.error("A scene takes numbers and bools only", metadata: ["value": "\(entry.value)"])
            throw OptionalError.notFound
        }

        // create scene if not exists
        if !home.actionSets.contains(where: { $0.name == entry.sceneName }) {
            try await home.addActionSet(named: entry.sceneName)
        }
        guard let scene = home.actionSets.first(where: { $0.name == entry.sceneName }) else {
            log.error("Could not find scene", metadata: ["scene": "\(entry.sceneName)"])
            throw OptionalError.notFound
        }

        let newAction = HMCharacteristicWriteAction(characteristic: characteristic, targetValue: target)
        let existing = scene.actions
            .compactMap { $0 as? HMCharacteristicWriteAction<NSCopying> }
            .filter { $0.characteristic == characteristic }
            .compactMap { existingAction -> (id: HMCharacteristicWriteAction<NSCopying>, target: NSNumber)? in
                (existingAction.targetValue as? NSNumber).map { (existingAction, $0) }
            }
        switch SceneActionDecision.decide(existing: existing, target: target) {
        case .keep:
            break
        case .replace(let outdated):
            try await scene.removeAction(outdated)
            try await scene.addAction(newAction)
        case .add:
            try await scene.addAction(newAction)
        }
    }

    public func trigger(scene sceneName: String) async throws {
        log.info("Triggering scene", metadata: ["scene": "\(sceneName)"])
        do {
            try await homeKitHomeManager.trigger(scene: sceneName)
        } catch {
            log.error("Failed to trigger scene", metadata: ["scene": "\(sceneName)", "error": "\(error)"])
            await homeKitHomeManager.handleCommandFailure(error)
            throw error
        }
    }

    /// The characteristic with this identifier.
    ///
    /// Must throw when there is none, not return: a silent success would let the server mark the command as
    /// executed and dedup every retry of it. Reachable whenever the homes list is transiently empty (e.g. during
    /// the 6h HMHomeManager reset).
    private func characteristic(_ identifier: String) async throws -> HMCharacteristic {
        let homes = await homeKitHomeManager.getHomes()
        let match = homes.flatMap(\.accessories)
            .flatMap(\.services)
            .flatMap(\.characteristics)
            .first { $0.uniqueIdentifier.uuidString == identifier }
        guard let match else {
            log.error("Failed to get characteristic", metadata: ["characteristic": "\(identifier)"])
            throw OptionalError.notFound
        }
        return match
    }
}
#endif
