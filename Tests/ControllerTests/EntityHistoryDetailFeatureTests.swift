//
//  EntityHistoryDetailFeatureTests.swift
//  ControllerTests
//

import ComposableArchitecture
@testable import Controller
import Foundation
import HAModels
import Testing

@MainActor
@Suite("EntityHistoryDetailFeature")
struct EntityHistoryDetailFeatureTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private let entity = EntityInfo(entityId: EntityId(placeId: "Bath", name: "Sensor", characteristicsName: nil, characteristic: .temperatureSensor))

    /// Paging through actions let a late page reach a screen that was already popped (TCA
    /// "missing element" warning); every page has to arrive from one effect.
    @Test("refresh loads every page from one effect")
    func refreshLoadsAllPages() async {
        let first = EntityHistoryItem(timestamp: Date(timeIntervalSince1970: 10), valueKind: "temperatureSensor", value: .number(21))
        let second = EntityHistoryItem(timestamp: Date(timeIntervalSince1970: 5), valueKind: "temperatureSensor", value: .number(20))
        let store = TestStore(initialState: EntityHistoryDetailFeature.State(entity: entity)) {
            EntityHistoryDetailFeature()
        } withDependencies: { [now] in
            $0.date.now = now
            $0.serverClient.getEntityHistory = { _, _, _, cursor, _, _ in
                if cursor == nil {
                    return EntityHistoryResponse(items: [first], nextCursor: first.timestamp)
                }
                return EntityHistoryResponse(items: [second], nextCursor: nil)
            }
        }

        await store.send(.refresh) { [now] in
            $0.isLoading = true
            $0.rangeEnd = now
            $0.replacesHistory = true
        }
        await store.receive(\.historyResponse.success) {
            $0.isLoading = false
            $0.replacesHistory = false
            $0.historyItems = [first]
        }
        await store.receive(\.historyResponse.success) {
            $0.historyItems = [first, second]
        }
    }

    @Test("every page asks for the value before the range")
    func everyPageAsksForPrevious() async {
        let first = EntityHistoryItem(timestamp: Date(timeIntervalSince1970: 10), valueKind: "temperatureSensor", value: .number(21))
        let previous = EntityHistoryItem(timestamp: Date(timeIntervalSince1970: 1), valueKind: "temperatureSensor", value: .number(19))
        let asked = LockIsolated<[Bool]>([])
        let store = TestStore(initialState: EntityHistoryDetailFeature.State(entity: entity)) {
            EntityHistoryDetailFeature()
        } withDependencies: { [now] in
            $0.date.now = now
            $0.serverClient.getEntityHistory = { _, _, _, cursor, _, includePrevious in
                asked.withValue { $0.append(includePrevious) }
                if cursor == nil {
                    return EntityHistoryResponse(items: [first], nextCursor: first.timestamp)
                }
                return EntityHistoryResponse(items: [previous], nextCursor: nil)
            }
        }
        store.exhaustivity = .off

        await store.send(.refresh)
        await store.skipReceivedActions()

        #expect(asked.value == [true, true])
        #expect(store.state.historyItems == [first, previous])
    }

    @Test("a reload keeps the shown items until the first page replaces them")
    func reloadKeepsItems() async {
        let old = EntityHistoryItem(timestamp: Date(timeIntervalSince1970: 1), valueKind: "temperatureSensor", value: .number(19))
        let fresh = EntityHistoryItem(timestamp: Date(timeIntervalSince1970: 10), valueKind: "temperatureSensor", value: .number(21))
        var state = EntityHistoryDetailFeature.State(entity: entity)
        state.historyItems = [old]
        let store = TestStore(initialState: state) {
            EntityHistoryDetailFeature()
        } withDependencies: { [now] in
            $0.date.now = now
            $0.serverClient.getEntityHistory = { _, _, _, _, _, _ in EntityHistoryResponse(items: [fresh], nextCursor: nil) }
        }

        await store.send(.refresh) { [now] in
            $0.isLoading = true
            $0.rangeEnd = now
            $0.replacesHistory = true
        }
        await store.receive(\.historyResponse.success) {
            $0.isLoading = false
            $0.replacesHistory = false
            $0.historyItems = [fresh]
        }
    }

    @Test("changing the time range reloads from scratch")
    func timeRangeReloads() async {
        let store = TestStore(initialState: EntityHistoryDetailFeature.State(entity: entity)) {
            EntityHistoryDetailFeature()
        } withDependencies: { [now] in
            $0.date.now = now
            $0.serverClient.getEntityHistory = { _, _, _, _, _, _ in EntityHistoryResponse(items: [], nextCursor: nil) }
        }

        await store.send(.binding(.set(\.timeRange, .week))) { [now] in
            $0.timeRange = .week
            $0.isLoading = true
            $0.rangeEnd = now
        }
        await store.receive(\.historyResponse.success) {
            $0.isLoading = false
        }
    }

    @Test("a failed load shows an alert")
    func failureShowsAlert() async {
        struct LoadError: Error {}
        let store = TestStore(initialState: EntityHistoryDetailFeature.State(entity: entity)) {
            EntityHistoryDetailFeature()
        } withDependencies: { [now] in
            $0.date.now = now
            $0.serverClient.getEntityHistory = { _, _, _, _, _, _ in throw LoadError() }
        }

        await store.send(.refresh) { [now] in
            $0.isLoading = true
            $0.rangeEnd = now
            $0.replacesHistory = true
        }
        await store.receive(\.historyResponse.failure) {
            $0.isLoading = false
            $0.alert = AlertState {
                TextState("Error")
            } actions: {
                ButtonState(action: .dismissError) {
                    TextState("OK")
                }
            } message: {
                TextState("Failed to load history: \(LoadError().localizedDescription)")
            }
        }
    }

    @Test("a number or a state can be plotted, a text value cannot")
    func canPlot() {
        let at = Date(timeIntervalSince1970: 10)
        func state(_ item: EntityHistoryItem) -> EntityHistoryDetailFeature.State {
            var state = EntityHistoryDetailFeature.State(entity: entity)
            state.historyItems = [item]
            return state
        }

        #expect(EntityHistoryDetailFeature.State(entity: entity).canPlot == false)
        #expect(state(EntityHistoryItem(timestamp: at, valueKind: "temperatureSensor", value: .number(21))).canPlot)
        #expect(state(EntityHistoryItem(timestamp: at, valueKind: "switcher", value: .bool(true))).canPlot)
        #expect(state(EntityHistoryItem(timestamp: at, valueKind: "futureKind", value: .text("abc"))).canPlot == false)
        #expect(state(EntityHistoryItem(timestamp: at, valueKind: "switcher", value: .bool(true))).isBoolean)
    }
}
