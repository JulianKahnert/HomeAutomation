//
//  HomekitInventoryZoneDbItem.swift
//  HomeAutomationServer
//

import Fluent
import Foundation
import HAHomeKitModels
import HAModels

/// One room of one zone of the HomeKit inventory (a zone without rooms: one row without a room). Replaced with
/// the inventory in one transaction, `syncedAt` is the time of that snapshot.
final class HomekitInventoryZoneDbItem: Model, @unchecked Sendable {
    static let schema = "homekitInventoryZones"

    @ID(custom: .id, generatedBy: .database)
    var id: Int64?

    @OptionalField(key: "homeIdentifier")
    var homeIdentifier: String?

    @OptionalField(key: "zoneIdentifier")
    var zoneIdentifier: String?

    @Field(key: "zoneName")
    var zoneName: String

    @OptionalField(key: "roomIdentifier")
    var roomIdentifier: String?

    @Field(key: "syncedAt")
    var syncedAt: Date

    init() {}

    init(_ row: HomeKitInventory.ZoneRow, syncedAt: Date) {
        homeIdentifier = row.homeIdentifier?.fitted(toScalars: HomekitInventoryDbItem.typeWidth)
        zoneIdentifier = row.zoneIdentifier?.fitted(toScalars: HomekitInventoryDbItem.typeWidth)
        zoneName = row.zoneName.fitted(toScalars: HomekitInventoryDbItem.nameWidth)
        roomIdentifier = row.roomIdentifier?.fitted(toScalars: HomekitInventoryDbItem.typeWidth)
        self.syncedAt = syncedAt
    }
}
