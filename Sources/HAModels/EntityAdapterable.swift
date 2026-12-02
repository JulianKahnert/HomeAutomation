//
//  EntityAdapterable.swift
//  
//
//  Created by Julian Kahnert on 03.07.24.
//

import Distributed

public protocol EntityAdapterable: DistributedActor {
    distributed func getAllEntitiesLive() async -> [EntityStorageItem]

    distributed func perform(_ action: HomeManagableAction) async throws
    distributed func trigger(scene sceneName: String) async throws

    /// Reads every readable property of these kinds and answers the items; a property that does not answer is left out.
    /// A query automation asks for values HomeKit does not report by itself (battery, temperature, humidity).
    distributed func read(kinds: [CharacteristicsType]) async throws -> [EntityStorageItem]

    /// The thermostats whose valve position and offset can be read.
    distributed func listThermostats() async throws -> [Thermostat]
    /// Reads one thermostat's valve position and offset; fails when it does not answer within 30 seconds.
    distributed func readThermostat(_ thermostat: Thermostat) async throws -> [EntityStorageItem]
}
