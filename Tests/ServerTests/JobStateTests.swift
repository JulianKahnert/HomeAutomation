//
//  JobStateTests.swift
//  HomeAutomation
//

import Foundation
@testable import ServerKit
import Testing

private struct Snapshot: Codable, Equatable {
    var boot: Date
    var pulses: Int
}

private struct Other: Codable, Equatable {
    var text: String
}

@Suite("Job state")
struct JobStateTests {
    private let at = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("A job loads what it saved")
    func saveAndLoad() async throws {
        let state = JobState(jobName: "gas", storage: InMemoryJobStateStorage())
        #expect(await state.load(Snapshot.self) == nil)
        try await state.save(Snapshot(boot: at, pulses: 12))
        #expect(await state.load(Snapshot.self) == Snapshot(boot: at, pulses: 12))
    }

    @Test("A second save overwrites the first")
    func overwrite() async throws {
        let state = JobState(jobName: "gas", storage: InMemoryJobStateStorage())
        try await state.save(Snapshot(boot: at, pulses: 1))
        try await state.save(Snapshot(boot: at, pulses: 2))
        #expect(await state.load(Snapshot.self)?.pulses == 2)
    }

    @Test("Two jobs see only their own state")
    func isolation() async throws {
        let storage = InMemoryJobStateStorage()
        let gas = JobState(jobName: "gas", storage: storage)
        let water = JobState(jobName: "water", storage: storage)
        try await gas.save(Snapshot(boot: at, pulses: 5))
        #expect(await water.load(Snapshot.self) == nil)
        try await water.save(Snapshot(boot: at, pulses: 9))
        #expect(await gas.load(Snapshot.self)?.pulses == 5)
        #expect(await water.load(Snapshot.self)?.pulses == 9)
    }

    @Test("A value that no longer decodes counts as no state")
    func undecodable() async throws {
        let state = JobState(jobName: "gas", storage: InMemoryJobStateStorage())
        try await state.save(Other(text: "old shape"))
        #expect(await state.load(Snapshot.self) == nil)
    }
}
