//
//  ServerOwnedKeyTests.swift
//  HomeAutomationKitTests
//

import Foundation
import HAModels
import Testing

@HomeManagerActor
struct ServerOwnedKeyTests {
    private let homeManager = MockHomeAdapter()
    private let home: HomeName = "Zuhause"
    private let room: RoomName = "Keller"

    @Test func aLookupWithoutANameFindsTheKeyWithoutOne() async throws {
        let homeKey = try #require(await homeManager.key(home: home, type: .temperatureSensor))
        let roomKey = try #require(await homeManager.key(home: home, room: room, type: .genericTemperature))
        #expect(homeKey.name == nil)
        #expect(roomKey.name == nil)
    }

    @Test func aLookupWithANameCarriesItIntoTheKey() async throws {
        let homeKey = try #require(await homeManager.key(home: home, type: .temperatureSensor, name: "Aussen"))
        let roomKey = try #require(await homeManager.key(home: home, room: room, type: .genericTemperature, name: "Vorlauf"))
        let unnamed = try #require(await homeManager.key(home: home, room: room, type: .genericTemperature))
        #expect(homeKey.name == "Aussen")
        #expect(roomKey.name == "Vorlauf")
        #expect(roomKey != unnamed)
        #expect(roomKey.owner == unnamed.owner)
    }
}
