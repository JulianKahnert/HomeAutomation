//
//  HomeKitAdapter+Delegates.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 21.07.24.
//

#if canImport(HomeKit)
import HAHomeKitModels
import HAModels
import HomeKit
import Logging
import Shared
import Synchronization
#if canImport(UIKit)
import UIKit
#endif

private extension [HMHome] {
    var readableCharacteristics: [HMCharacteristic] {
        flatMap(\.accessories).flatMap(\.services).flatMap(\.characteristics).filter(\.isReadable)
    }
}

private struct InventoryTimeout: Error {}

/// The values of an inventory read so far, filled by concurrent reads.
private final class InventoryValues: Sendable {
    private let storage = Mutex<[UUID: String]>([:])
    private let homeList = Mutex<[HMHome]>([])

    func set(homes: [HMHome]) {
        homeList.withLock { $0 = homes }
    }

    func homes() -> [HMHome] {
        homeList.withLock { $0 }
    }

    func set(_ text: String, for id: UUID) {
        storage.withLock { $0[id] = text }
    }

    func snapshot() -> [UUID: String] {
        storage.withLock { $0 }
    }
}

private extension HMHome {
    func inventory(values: [UUID: String]) -> HomeKitInventory.Home {
        let allRooms = rooms + [roomForEntireHome()]
        var seen = Set<UUID>()
        let inventoryRooms = allRooms.filter { seen.insert($0.uniqueIdentifier).inserted }.map { room in
            HomeKitInventory.Room(name: room.name,
                                  accessories: room.accessories.map { $0.inventory(values: values) },
                                  uniqueIdentifier: room.uniqueIdentifier.uuidString)
        }
        let inventoryZones = zones.map { zone in
            HomeKitInventory.Zone(name: zone.name,
                                  uniqueIdentifier: zone.uniqueIdentifier.uuidString,
                                  roomIdentifiers: zone.rooms.map(\.uniqueIdentifier.uuidString))
        }
        return HomeKitInventory.Home(name: name, rooms: inventoryRooms, zones: inventoryZones, uniqueIdentifier: uniqueIdentifier.uuidString)
    }
}

private extension HMAccessory {
    /// The serial number HomeKit has cached in the accessory information service; empty counts as none (the model does that).
    var serialNumber: String? {
        services.flatMap(\.characteristics)
            .first { $0.characteristicType == HMCharacteristicTypeSerialNumber }?
            .value as? String
    }

    func inventory(values: [UUID: String]) -> HomeKitInventory.Accessory {
        HomeKitInventory.Accessory(
            name: name,
            manufacturer: manufacturer,
            model: model,
            category: category.localizedDescription,
            isReachable: isReachable,
            services: services.map { service in
                HomeKitInventory.Service(
                    type: service.serviceType,
                    typeDescription: service.localizedDescription,
                    name: service.name,
                    isPrimary: service.isPrimaryService,
                    characteristics: service.characteristics.map { $0.inventory(value: values[$0.uniqueIdentifier]) },
                    matterEndpointID: service.matterEndpointID.map { "\($0)" },
                    uniqueIdentifier: service.uniqueIdentifier.uuidString
                )
            },
            serialNumber: serialNumber,
            matterNodeID: matterNodeID.map { "\($0)" },
            uniqueIdentifier: uniqueIdentifier.uuidString
        )
    }
}

extension HomeKitAdapter {
    final class HomeKitHomeManager: NSObject, @unchecked Sendable {
        private let log = Logger(label: "HomeKitHomeManager")
        private var manager: HMHomeManager
        /// The manager replaced by the last reset, kept alive until its successor delivered homes so
        /// the homes still published keep working in between.
        private var retiredManager: HMHomeManager?

        // push new homes to subscribers
        // the stream will return all homes that are available (unfiltered)
        private let homesPublisher = AsyncCurrentValuePublisher<[HMHome]>()

        // push the raw reports of characteristics to subscribers; nothing is filtered or interpreted
        let reportStream: AsyncStream<RawReport>
        private let reportStreamContinuation: AsyncStream<RawReport>.Continuation

        /// One element whenever the homes changed in a way the inventory shows (a room change, an added or removed
        /// accessory, a rename); the server then pulls the inventory at once instead of at the next daily refresh.
        /// Buffers the newest one: a burst of callbacks is one change.
        let inventoryChanges: AsyncStream<Void>
        private let inventoryChangesContinuation: AsyncStream<Void>.Continuation

        /// The characteristic types the server wants subscribed (upper case UUID text), see `setSubscriptions(_:)`.
        private let subscriptionStore: SubscribedTypesStore
        private let subscribedTypes: Mutex<Set<String>>

        /// The only path that runs `updateEntities()`. A single reachability flap makes HomeKit fire
        /// a burst of delegate callbacks, and each one would otherwise start a full rescan that
        /// re-yields every entity; the debouncer collapses the burst and keeps rescans from
        /// overlapping. Assigned before the delegates so no callback can find it missing.
        private var entityUpdateDebouncer: AsyncDebouncer!

        /// Reasons for the next `updateEntities()` to re-register every notification, see
        /// `NotificationResubscription`.
        private let resubscribeRequests = ResubscribeRequests()

        init(reportStream: AsyncStream<RawReport>,
             reportStreamContinuation: AsyncStream<RawReport>.Continuation,
             subscriptions: SubscribedTypesStore) {
            self.reportStream = reportStream
            self.reportStreamContinuation = reportStreamContinuation
            self.subscriptionStore = subscriptions
            (inventoryChanges, inventoryChangesContinuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
            // Without a stored list the adapter subscribes to nothing until the server sends one.
            self.subscribedTypes = Mutex(subscriptions.load())

            manager = HMHomeManager()
            super.init()
            entityUpdateDebouncer = AsyncDebouncer(delay: .seconds(5)) { [weak self] in
                await self?.updateEntities()
            }
            manager.delegate = self

            startManagerResets()
        }

        /// The longest the whole inventory may take (waiting for the homes and reading the values); it stays below
        /// `StarActorSystem`'s remote call timeout (30 s). A value not read in time is left out.
        static let inventoryTimeout: Duration = .seconds(20)
        /// How many values are read at the same time, so a timed-out inventory leaves only this many reads running
        /// (HomeKit's `readValue()` ignores cancellation).
        private static let inventoryReadWidth = 8

        /// Everything HomeKit knows: homes, rooms, accessories, services and characteristics, for any accessory type.
        func inventory() async -> HomeKitInventory {
            let values = InventoryValues()
            do {
                try await raceTimeout(Self.inventoryTimeout, timeoutError: { InventoryTimeout() }, operation: { [homesPublisher] in
                    let homes = await homesPublisher.get()
                    values.set(homes: homes)
                    var pending = homes.flatMap(\.accessories).flatMap(\.services).flatMap(\.characteristics).filter(\.isReadable)[...].makeIterator()
                    await withTaskGroup(of: Void.self) { group in
                        func addNext() -> Bool {
                            guard !Task.isCancelled, let characteristic = pending.next() else { return false }
                            group.addTask(priority: .low) {
                                if let text = await characteristic.inventoryValue() {
                                    values.set(text, for: characteristic.uniqueIdentifier)
                                }
                            }
                            return true
                        }
                        var started = 0
                        while started < Self.inventoryReadWidth, addNext() {
                            started += 1
                        }
                        while await group.next() != nil {
                            _ = addNext()
                        }
                    }
                })
            } catch {
                log.warning("HomeKit inventory: not complete in time", metadata: ["error": "\(error)"])
            }
            let homes = values.homes()
            let texts = values.snapshot()
            return HomeKitInventory(homes: homes.map { $0.inventory(values: texts) })
        }

        func getHomes() async -> [HMHome] {
            await homesPublisher.get()
        }

        func trigger(scene sceneName: String) async throws {
            // The published homes, not `manager.homes`: `resetManager()` swaps `manager` on the main
            // actor, and the new manager has no homes until its first `homeManagerDidUpdateHomes`.
            let homes = await homesPublisher.get()
            let actionSet = try homes.flatMap(\.actionSets).first(where: { $0.name == sceneName }).get(with: log)
            let home = try actionSet.home.get(with: log)

            log.info("Executing action set: \(actionSet.name) [\(home.description)]")
            do {
                try await home.executeActionSet(actionSet)
            } catch {
                log.error("Failed to execute action set '\(actionSet.name)': \(error)")
                throw error
            }
        }

        /// Request a full entity refresh after the debounce delay.
        func scheduleEntityUpdate() async {
            await entityUpdateDebouncer.schedule()
        }

        /// A command refused with Code=80 while the app is not in the background means `homed`
        /// dropped the registrations, so force a resubscribe.
        func handleCommandFailure(_ error: any Error) async {
            guard NotificationResubscription.isBackgroundAccessDenied(error) else { return }
            #if canImport(UIKit)
            let isBackground = await MainActor.run { UIApplication.shared.applicationState == .background }
            guard !isBackground else { return }
            #endif
            // While `homed` still refuses, every resubscribe fails too; the server's retries must
            // not turn into one full resubscribe of every characteristic per debounce window.
            guard await resubscribeRequests.request(reason: "backgroundAccessDenied",
                                                    notWithin: .seconds(60),
                                                    now: .now) else { return }
            await scheduleEntityUpdate()
        }

        /// Request a full entity refresh without waiting for the debounce delay — a reconnect resync
        /// must not be deferred or coalesced away — but still serialized against a running refresh.
        func updateEntitiesNow() async {
            await entityUpdateDebouncer.runNow()
        }

        private func updateEntities() async {
            let start = ContinuousClock.now
            let homes = await homesPublisher.get()

            let allCharacteristics = Set(homes.flatMap(\.accessories)
                .flatMap(\.services)
                .flatMap(\.characteristics)
                .filter(\.isReadable)
                .filter(\.isNotifiable))

            log.info("updateEntities() — processing \(allCharacteristics.count) characteristics")

            let resubscribeReasons = await resubscribeRequests.take()
            let types = subscribedTypes.withLock { $0 }

            // subscribe all new characteristics
            var subscriptionChanges = 0
            var subscriptionErrors = 0
            for characteristic in allCharacteristics.sorted() {
                guard let accessory = characteristic.service?.accessory else {
                    // The back-reference can be transiently nil while HomeKit re-builds its object
                    // graph; the next rescan picks the characteristic up again.
                    log.error("Could not set delegate on accessory of characteristic \(characteristic.uniqueIdentifier.uuidString)")
                    continue
                }

                accessory.delegate = self

                let shouldSubscribe = types.contains(characteristic.characteristicType.uppercased())
                // The type UUIDs identify characteristics HomeKit only calls "Custom", e.g. Eve's valve position.
                log.debug("Characteristic found", metadata: characteristic.logMetadata.merging([
                    "shouldSubscribe": "\(shouldSubscribe)"
                ]) { _, new in new })

                do {
                    let requests = NotificationResubscription.notificationRequests(
                        shouldSubscribe: shouldSubscribe,
                        isNotificationEnabled: characteristic.isNotificationEnabled,
                        force: resubscribeReasons != nil)
                    for enable in requests {
                        try await characteristic.enableNotification(enable)
                    }
                    if !requests.isEmpty {
                        subscriptionChanges += 1
                    }
                } catch {
                    // This path runs on every reconnect resync, so it must never
                    // assert/crash — transient HomeKit errors are expected here.
                    subscriptionErrors += 1
                    log.error("Failed to enable notification on accessory \(accessory.name) - error \(error)")
                }
            }

            // send the values of all subscribed characteristics initially
            await yieldReadings(of: homes.readableCharacteristics.filter { types.contains($0.characteristicType.uppercased()) }, priority: .medium)

            if let resubscribeReasons {
                log.info("Resubscribed characteristic notifications", metadata: [
                    "reasons": "\(resubscribeReasons.joined(separator: ","))",
                    "characteristics": "\(allCharacteristics.filter { types.contains($0.characteristicType.uppercased()) }.count)",
                    "failures": "\(subscriptionErrors)"
                ])
            }

            let duration = start.duration(to: .now)
            log.info("updateEntities() — completed in \(duration) (changes: \(subscriptionChanges), errors: \(subscriptionErrors))")
        }

        /// Reads `characteristics` once each and yields the values onto the report stream.
        private func yieldReadings(of characteristics: [HMCharacteristic], priority: TaskPriority) async {
            let jobs: [@Sendable () async -> RawReport?] = characteristics.map { characteristic in
                { await characteristic.rawReport() }
            }
            // Each reading goes on as soon as its read finished, not when the slowest read did.
            await passOnAsCompleted(jobs, priority: priority) { report in
                self.reportStreamContinuation.yield(report)
            }
        }

        /// Keeps the list of types the server wants subscribed and applies it: new types are subscribed, types that
        /// left the list are not any more, and the values of the subscribed ones are sent once.
        func setSubscriptions(_ list: SubscriptionList) async {
            subscriptionStore.save(list)
            let types = Set(list.types.map { $0.uppercased() })
            let changed = subscribedTypes.withLock { current in
                defer { current = types }
                return current != types
            }
            log.info("Subscription list set", metadata: ["types": "\(types.count)", "changed": "\(changed)"])
            await updateEntitiesNow()
        }

        private func update(homes: [HMHome], resubscribeReason: String? = nil, releasesRetiredManager: Bool = false) {
            log.info("update(homes:) — starting with \(homes.count) homes")
            for home in homes {
                home.delegate = self
            }

            // `homesPublisher` stays immediate: `read(_:)` and `write(_:)` read the
            // homes through it, and its first value unblocks callers that are already waiting.
            Task {
                await homesPublisher.send(homes)
                if releasesRetiredManager {
                    // Only now nobody reads the old manager's homes any more. On the main actor
                    // like `resetManager()`, which sets it.
                    await MainActor.run { self.retiredManager = nil }
                }
                if let resubscribeReason {
                    await resubscribeRequests.request(reason: resubscribeReason)
                }
                await scheduleEntityUpdate()
            }
        }

        /// HomeKit delegate callbacks seem to stop after some hours, so a fresh `HMHomeManager`
        /// replaces the old one every 6 h. Its `homeManagerDidUpdateHomes` forces a resubscribe.
        private func startManagerResets() {
            Task { @MainActor [weak self] in
                while true {
                    do {
                        try await Task.sleep(for: .hours(6))
                    } catch {
                        return
                    }
                    guard let self else { return }
                    resetManager()
                }
            }
        }

        @MainActor
        private func resetManager() {
            log.info("Resetting HMHomeManager to create a new HomeKit connection")
            manager.delegate = nil
            retiredManager = manager
            manager = HMHomeManager()
            manager.delegate = self
        }

        private func checkAuthorization() {
            if manager.authorizationStatus != .authorized {
                log.critical("homeManager.authorizationStatus - not authorized")
            }
        }
    }
}

extension HomeKitAdapter.HomeKitHomeManager: HMHomeManagerDelegate {
    func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        log.info("homeManager.homeManagerDidUpdateHomes")
        // Without permission HomeKit delivers no homes; publishing that empty list would answer the server's inventory pull with nothing.
        guard manager.authorizationStatus.contains(.authorized) else {
            log.warning("homeManager.homeManagerDidUpdateHomes - not authorized, homes not published")
            return
        }
        // also the first callback of the manager created by a reset, whose registrations start empty
        update(homes: manager.homes, resubscribeReason: "homeManagerDidUpdateHomes", releasesRetiredManager: true)
        // The server's pull on the handshake may have found no homes (permission granted later): tell it to pull again.
        inventoryChangesContinuation.yield()
    }
    func homeManager(_ manager: HMHomeManager, didUpdate status: HMHomeManagerAuthorizationStatus) {
        log.info("homeManager.didUpdate \(status.rawValue)")
        checkAuthorization()
        // Once permission is granted, HomeKit delivers the homes via `homeManagerDidUpdateHomes`; publish only then.
        guard status.contains(.authorized) else { return }
        update(homes: manager.homes)
    }
}

extension HomeKitAdapter.HomeKitHomeManager: HMHomeDelegate {
    func home(_ home: HMHome, didAdd accessory: HMAccessory) {
        log.info("home:didAdd accessory", metadata: ["accessory": "\(accessory.name)"])
        update(homes: manager.homes)
        inventoryChangesContinuation.yield()
    }

    func home(_ home: HMHome, didRemove accessory: HMAccessory) {
        log.info("home:didRemove accessory", metadata: ["accessory": "\(accessory.name)"])
        update(homes: manager.homes)
        inventoryChangesContinuation.yield()
    }

    /// The accessory moved to another room: the server's directory ends its placement and begins a new one.
    func home(_ home: HMHome, didUpdate room: HMRoom, for accessory: HMAccessory) {
        log.info("home:didUpdate room for accessory", metadata: ["accessory": "\(accessory.name)", "room": "\(room.name)"])
        update(homes: manager.homes)
        inventoryChangesContinuation.yield()
    }

    func home(_ home: HMHome, didAdd room: HMRoom) {
        log.info("home:didAdd room", metadata: ["room": "\(room.name)"])
        inventoryChangesContinuation.yield()
    }

    func home(_ home: HMHome, didRemove room: HMRoom) {
        log.info("home:didRemove room", metadata: ["room": "\(room.name)"])
        inventoryChangesContinuation.yield()
    }

    func home(_ home: HMHome, didUpdateNameFor room: HMRoom) {
        log.info("home:didUpdateNameFor room", metadata: ["room": "\(room.name)"])
        inventoryChangesContinuation.yield()
    }

    func homeDidUpdateName(_ home: HMHome) {
        log.info("homeDidUpdateName", metadata: ["home": "\(home.name)"])
        inventoryChangesContinuation.yield()
    }

    func home(_ home: HMHome, didAdd zone: HMZone) {
        log.info("home:didAdd zone", metadata: ["zone": "\(zone.name)"])
        inventoryChangesContinuation.yield()
    }

    func home(_ home: HMHome, didRemove zone: HMZone) {
        log.info("home:didRemove zone", metadata: ["zone": "\(zone.name)"])
        inventoryChangesContinuation.yield()
    }

    func home(_ home: HMHome, didAdd room: HMRoom, to zone: HMZone) {
        log.info("home:didAdd room to zone", metadata: ["room": "\(room.name)", "zone": "\(zone.name)"])
        inventoryChangesContinuation.yield()
    }

    func home(_ home: HMHome, didRemove room: HMRoom, from zone: HMZone) {
        log.info("home:didRemove room from zone", metadata: ["room": "\(room.name)", "zone": "\(zone.name)"])
        inventoryChangesContinuation.yield()
    }

    func home(_ home: HMHome, didEncounterError error: any Error, for accessory: HMAccessory) {
        log.error("home:didEncounterError accessory '\(accessory.name)': \(error)")
        update(homes: manager.homes)
    }

    func home(_ home: HMHome, didUnblockAccessory accessory: HMAccessory) {
        log.info("home:didUnblockAccessory accessory \(accessory.name)")
        update(homes: manager.homes)
    }
}

extension HomeKitAdapter.HomeKitHomeManager: HMAccessoryDelegate {
    func accessoryDidUpdateName(_ accessory: HMAccessory) {
        log.info("accessory:accessoryDidUpdateName(HMAccessory)", metadata: ["accessory": "\(accessory.name)"])
        update(homes: manager.homes)
        inventoryChangesContinuation.yield()

    }
    func accessoryDidUpdateReachability(_ accessory: HMAccessory) {
        log.info("accessory:accessoryDidUpdateReachability(HMAccessory) \(accessory.name)")
        update(homes: manager.homes)

    }
    func accessoryDidUpdateServices(_ accessory: HMAccessory) {
        log.info("accessory:accessoryDidUpdateServices(HMAccessory) \(accessory.name)")
        update(homes: manager.homes)
    }
    func accessory(_ accessory: HMAccessory, didUpdateNameFor: HMService) {
        log.info("accessory:accessory(HMAccessory, didUpdateNameFor: HMService) \(accessory.name)")
        update(homes: manager.homes)
    }
    func accessory(_ accessory: HMAccessory, service: HMService, didUpdateValueFor characteristic: HMCharacteristic) {
        Task {
            // The notification carries the value: no second read, which a sleepy battery sensor may fail.
            let report = await characteristic.rawReport(readingFirst: false)
            log.debug("Characteristic updated", metadata: ["room": "\(accessory.room?.name ?? "")", "service": "\(characteristic.service?.name ?? "")", "characteristic": "\(characteristic.localizedDescription)"])
            guard let report else { return }
            self.reportStreamContinuation.yield(report)
        }
    }
    func accessory(_ accessory: HMAccessory, didUpdateAssociatedServiceTypeFor: HMService) {
        log.info("accessory:accessory(HMAccessory, didUpdateAssociatedServiceTypeFor: HMService) \(accessory.name)")
        update(homes: manager.homes)
    }
    func accessory(_ accessory: HMAccessory, didAdd: HMAccessoryProfile) {
        log.info("accessory:accessory(HMAccessory, didAdd: HMAccessoryProfile) \(accessory.name)")
        update(homes: manager.homes)
    }
    func accessory(_ accessory: HMAccessory, didRemove: HMAccessoryProfile) {
        log.info("accessory:accessory(HMAccessory, didRemove: HMAccessoryProfile) \(accessory.name)")
        update(homes: manager.homes)
    }
    func accessory(_ accessory: HMAccessory, didUpdateFirmwareVersion: String) {
        log.info("accessory:accessory(HMAccessory, didUpdateFirmwareVersion: String) \(accessory.name)")
        update(homes: manager.homes)
    }
}
#endif
