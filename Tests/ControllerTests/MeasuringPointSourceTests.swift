//
//  MeasuringPointSourceTests.swift
//  ControllerTests
//

import ComposableArchitecture
@testable import Controller
import Foundation
import HAModels
import Testing

@MainActor
@Suite("MeasuringPointSource")
struct MeasuringPointSourceTests {
    private let owner = PropertyOwner.function(FunctionID())

    @Test("a named key shows its measuring point")
    func namedKey() {
        let key = PropertyKey(owner: owner, type: .electricityImportReading, name: "Stromzähler (Gateway)")
        #expect(MeasuringPointSource.name(for: key) == "Stromzähler (Gateway)")
    }

    @Test("unnamed electricity readings fall back to Tibber Pulse")
    func unnamedElectricity() {
        for type in [CharacteristicsType.electricityImportReading, .electricityExportReading] {
            #expect(MeasuringPointSource.name(for: PropertyKey(owner: owner, type: type)) == "Tibber Pulse")
        }
    }

    @Test("an unnamed key of another type has no source")
    func unnamedOther() {
        #expect(MeasuringPointSource.name(for: PropertyKey(owner: owner, type: .temperatureSensor)) == nil)
    }

    @Test("origins map to readable labels, unknown ones stay raw")
    func originLabels() {
        #expect(MeasuringPointSource.label(forOrigin: "tibber-pulse") == "Tibber Pulse")
        #expect(MeasuringPointSource.label(forOrigin: "smgw-han") == "Stromzähler (Gateway)")
        #expect(MeasuringPointSource.label(forOrigin: "server") == "server")
    }

    @Test("the history state exposes the source of its entity")
    func stateSourceName() {
        let entity = EntityInfo(key: PropertyKey(owner: owner, type: .electricityImportReading), title: "Meter")
        #expect(EntityHistoryDetailFeature.State(entity: entity).sourceName == "Tibber Pulse")
        #expect(EntityHistoryDetailFeature.State(functionId: UUID(), valueKind: .temperatureSensor, title: "T").sourceName == nil)
    }
}
