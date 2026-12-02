//
//  FireplaceAnswerMappingTests.swift
//  ControllerTests
//

import Foundation
import HAModels
@testable import ServerClient
import Testing

struct FireplaceAnswerMappingTests {
    private let since = Date(timeIntervalSince1970: 1_000)
    private let room = RoomID(UUID(uuidString: "00000000-0000-0000-0000-0000000000AA").unwrapped)
    private var key: PropertyKey { PropertyKey(room: room, type: .fireplaceState) }

    private func answer(_ value: Components.Schemas.Value) throws -> Components.Schemas.EntityState {
        try .init(key: .init(key), valueKind: CharacteristicsType.fireplaceState.rawValue, value: value, changed: true, timestamp: since)
    }

    @Test func anOnAnswerIsOnSinceItsTimestamp() throws {
        let state = FireplaceState(try answer(.case1(true)))

        #expect(state.isOn)
        #expect(state.since == since)
    }

    @Test func anOffAnswerIsOff() throws {
        #expect(FireplaceState(try answer(.case1(false))) == .off)
    }

    @Test func anAnswerThatIsNoBooleanIsOff() throws {
        #expect(FireplaceState(try answer(.case3("on"))) == .off)
    }

    @Test func theServerNamesTheQuestionAndTheEnd() {
        let body = Components.Schemas.Fireplace(roomId: room.raw.uuidString,
                                                roomName: "Hütte",
                                                 homeName: "Zuhause",
                                                 isOn: true,
                                                since: since,
                                                asksAt: since.addingTimeInterval(60),
                                                isAsking: true,
                                                endsAt: since.addingTimeInterval(120))
        let state = FireplaceState(body)

        #expect(state.asksAt == since.addingTimeInterval(60))
        #expect(state.isAsking)
        #expect(state.endsAt == since.addingTimeInterval(120))
    }

    @Test func aServerWithoutTheQuestionIsNotAsking() {
        #expect(!FireplaceState(Components.Schemas.Fireplace(roomId: room.raw.uuidString, roomName: "Hütte", homeName: "Zuhause", isOn: true, since: since)).isAsking)
    }

    @Test func theRequestNamesTheRoomWithTheFireplaceStateType() throws {
        let payload = try Components.Schemas.PropertyKey(key)

        #expect(payload.level == .room)
        #expect(payload.id == room.raw.uuidString)
        #expect(payload.characteristicType == CharacteristicsType.fireplaceState.rawValue)
        #expect(PropertyKey(payload) == key)
    }

    @Test func aFireplaceOfTheListKeepsItsRoomAndNames() throws {
        let body = Components.Schemas.Fireplace(roomId: room.raw.uuidString, roomName: "Hütte", homeName: "Zuhause", isOn: true, since: since)
        let info = try #require(FireplaceInfo(body))

        #expect(info.roomID == room)
        #expect(info.roomName == "Hütte")
        #expect(info.homeName == "Zuhause")
        #expect(info.state.isOn)
    }

    @Test func aFireplaceWithoutAUUIDAsRoomIsDropped() {
        #expect(FireplaceInfo(Components.Schemas.Fireplace(roomId: "Hütte", roomName: "Hütte", homeName: "Zuhause", isOn: false)) == nil)
    }
}
