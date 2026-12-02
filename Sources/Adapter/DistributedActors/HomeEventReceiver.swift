//
//  HomeEventReceiver.swift
//  Shared
//
//  Created by Julian Kahnert on 31.01.25.
//

import Distributed
import HAHomeKitModels
import Logging
import Shared
import StarActorSystem

/// Receiver of the raw reports the adapter passes on
///
/// This should be instantiated on the server. What a report means (type, value, colour, vendor characteristic)
/// is for the server's AdapterBridge, not for this link (ADR-012).
public distributed actor HomeEventReceiver {
    private let log = Logger(label: "HomeEventReceiver")

    public typealias ActorSystem = StarActorSystem

    private let report: @Sendable ([RawReport]) async -> Void
    private let inventoryChanged: @Sendable () async -> Void

    /// - Parameters:
    ///   - report: Hands the raw reports to the server's AdapterBridge; awaited, so reports reach it in the order they
    ///     were sent.
    ///   - inventoryChanged: The adapter saw HomeKit change rooms, accessories or names: the server pulls the inventory.
    public init(report: @escaping @Sendable ([RawReport]) async -> Void,
                inventoryChanged: @escaping @Sendable () async -> Void = {},
                actorSystem: ActorSystem) {
        self.actorSystem = actorSystem
        self.report = report
        self.inventoryChanged = inventoryChanged
    }

    /// HomeKit's homes changed in a way the inventory shows (an accessory moved to another room, was added, removed or
    /// renamed). The adapter sends no inventory with it; the server asks for it, so the directory follows at once.
    public distributed func inventoryDidChange() async {
        log.info("HomeKit reports a change of the inventory")
        await inventoryChanged()
    }

    /// process the raw reports of HomeKit characteristics, in the order HomeKit delivered them
    public distributed func process(reports: [RawReport]) async {
        log.debug("Processing incoming raw reports", metadata: ["reports": "\(reports.count)"])
        await report(reports)
    }
}
