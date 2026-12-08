//
//  OriginTests.swift
//  HomeAutomation
//

import Foundation
@testable import HAModels
@testable import ServerKit
import Testing

struct OriginTests {
    private let key = testKey(placeId: "room", name: "lamp", characteristic: .switcher)

    @Test("A stored state keeps its origin", arguments: [Origin.homekit, Origin.server, Origin.job("valves")])
    func storedStateKeepsOrigin(origin: Origin) throws {
        let item = EntityStorageItem(key: key, isDeviceOn: true, origin: origin)
        let entity = EntityDbItem(key: key)
        let change = EntityChangeDbItem(entityId: UUID(), timestamp: item.timestamp, value: .bool(true), origin: item.origin.rawValue)

        let restored = try #require(EntityStorageItem(entity: entity, change: change))

        #expect(restored.origin == origin)
    }

    @Test("The API carries the origin of a change")
    func apiCarriesOrigin() {
        let item = EntityStorageItem(key: key, isDeviceOn: true, origin: .job("valves"))

        #expect(Components.Schemas.HistoryEntry(PropertyChange(id: 1, timestamp: item.timestamp, value: item.value, origin: item.origin.rawValue), origin: true).o == "valves")
        #expect(EntityHistoryItem(item).origin == "valves")
    }
}
