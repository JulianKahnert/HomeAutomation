//
//  HomekitInventoryMetadataTests.swift
//  HomeAutomationServer
//

import Foundation
@testable import HAHomeKitModels
@testable import HAModels
@testable import ServerKit
import Testing

/// The metadata of a characteristic (format, unit, minimum, maximum, step) is passed on as HomeKit has it.
struct HomekitInventoryMetadataTests {
    static let metadata = HomeKitInventory.Characteristic(
        type: "00000035-0000-1000-8000-0026BB765291",
        typeDescription: "Target Temperature",
        isReadable: true,
        isNotifiable: true,
        isWritable: true,
        mappedType: .targetTemperature,
        value: "21",
        format: "float",
        units: "celsius",
        minimumValue: 10,
        maximumValue: 38,
        stepValue: 0.5
    )

    @Test("The metadata survives the wire and reaches the stored row")
    func metadataIsStored() throws {
        let decoded = try JSONDecoder().decode(HomeKitInventory.Characteristic.self, from: JSONEncoder().encode(Self.metadata))
        #expect(decoded == Self.metadata)

        let service = HomeKitInventory.Service(type: "4A", typeDescription: "Thermostat", name: "T", isPrimary: true, characteristics: [Self.metadata])
        let accessory = HomeKitInventory.Accessory(name: "A", category: "Thermostat", isReachable: true, services: [service])
        let inventory = HomeKitInventory(homes: [HomeKitInventory.Home(name: "H", rooms: [HomeKitInventory.Room(name: "R", accessories: [accessory])])])
        let item = HomekitInventoryDbItem(try #require(inventory.rows.first), syncedAt: Date())
        #expect(item.format == "float")
        #expect(item.units == "celsius")
        #expect(item.minimumValue == 10)
        #expect(item.maximumValue == 38)
        #expect(item.stepValue == 0.5)
    }

    @Test("An inventory of an adapter without metadata still decodes")
    func oldAdapterWithoutMetadata() throws {
        let json = #"{"type":"T","typeDescription":"d","isReadable":true,"isNotifiable":false,"isWritable":false}"#
        let decoded = try JSONDecoder().decode(HomeKitInventory.Characteristic.self, from: Data(json.utf8))
        #expect(decoded.format == nil && decoded.stepValue == nil)
    }
}
