//
//  InMemoryDeviceDirectory.swift
//  HomeAutomationServer
//

import Foundation
@testable import ServerKit

/// The device directory with its placements in memory: the double of every test that needs devices, functions or
/// placements without a database. It applies changes with the same rules as a store (a placement is only opened or ended).
actor InMemoryDeviceDirectory: DeviceDirectoryStore {
    private var state = DirectorySnapshot()

    init(_ initial: DirectorySnapshot = DirectorySnapshot()) {
        state = initial
    }

    func snapshot() async throws -> DirectorySnapshot { state }

    func apply(_ changes: DirectoryChanges) async throws {
        state.apply(changes)
    }

    // MARK: Reading helpers for tests

    func devices() -> [DirectoryDevice] { state.devices }

    func functions(of deviceID: UUID) -> [DirectoryFunction] { state.functions.filter { $0.deviceID == deviceID } }

    func placements(of deviceID: UUID) -> [DirectoryPlacement] {
        state.placements.filter { $0.deviceID == deviceID }.sorted { $0.from < $1.from }
    }

    func roomName(_ id: UUID) -> String? { state.rooms.first { $0.id == id }?.name }
}
