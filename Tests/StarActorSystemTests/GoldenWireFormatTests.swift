//
//  GoldenWireFormatTests.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 26.07.26.
//
//  Freezes the wire format. Wire evolution is ADDITIVE-ONLY: if one of these
//  tests fails, the change breaks compatibility with deployed peers.
//

import Foundation
import HAModels
@testable import StarActorSystem
import Testing

struct GoldenWireFormatTests {

    private func encodeSorted(_ envelope: WireEnvelope) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try #require(String(bytes: try encoder.encode(envelope), encoding: .utf8))
    }

    @Test("Golden hello envelope JSON")
    func goldenHello() throws {
        let json = try encodeSorted(.hello(Hello(protocolVersion: StarActorSystem.protocolVersion)))
        #expect(json == #"{"hello":{"_0":{"protocolVersion":5}}}"#)
    }

    @Test("The protocol version is 5, the one of the house model")
    func protocolVersionIsFive() {
        #expect(StarActorSystem.protocolVersion == 5)
    }

    /// The key of a stored value on the wire: the level and id of the owner plus the type (ADR-010), no names.
    private static let functionID = FunctionID(UUID(uuidString: "00000000-0000-0000-0000-0000000000F1").unwrapped)

    @Test("Golden entity state JSON carries the property key, value kind and value")
    func goldenEntityState() throws {
        let key = PropertyKey(function: Self.functionID, type: .temperatureSensor)
        let date = Date(timeIntervalSinceReferenceDate: 1000)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let item = try #require(EntityStorageItem(key: key, timestamp: date, value: .number(21.5), origin: .homekit))
        let json = try #require(String(bytes: try encoder.encode(item), encoding: .utf8))
        #expect(json == #"{"key":{"owner":{"id":"00000000-0000-0000-0000-0000000000F1","level":"function"},"type":"temperatureSensor"},"kind":"temperatureSensor","origin":"homekit","timestamp":1000,"value":{"number":{"_0":21.5}}}"#)
        let colorKey = PropertyKey(function: Self.functionID, type: .color)
        let text = try #require(EntityStorageItem(key: colorKey, timestamp: date, value: .text("0.5 0.25 1.0"), origin: .homekit))
        #expect(String(bytes: try encoder.encode(text), encoding: .utf8)?.contains(#""value":{"text":{"_0":"0.5 0.25 1.0"}}"#) == true)
    }

    @Test("Golden property key JSON names the level of the owner for a function, a room and a home")
    func goldenPropertyKey() throws {
        let id = try #require(UUID(uuidString: "00000000-0000-0000-0000-0000000000A1"))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let expected = [
            (PropertyKey(owner: .function(FunctionID(id)), type: .switcher), "function", "switcher"),
            (PropertyKey(owner: .room(RoomID(id)), type: .fireplaceState), "room", "fireplaceState"),
            (PropertyKey(owner: .home(HomeID(id)), type: .energyPrice), "home", "energyPrice")
        ]
        for (key, level, type) in expected {
            let json = String(bytes: try encoder.encode(key), encoding: .utf8)
            #expect(json == #"{"owner":{"id":"00000000-0000-0000-0000-0000000000A1","level":"\#(level)"},"type":"\#(type)"}"#)
            #expect(try JSONDecoder().decode(PropertyKey.self, from: try encoder.encode(key)) == key)
        }
    }

    @Test("Every value kind survives the wire with the same value")
    func entityStateRoundTrip() throws {
        for type in CharacteristicsType.allCases {
            let key = PropertyKey(function: Self.functionID, type: type)
            let value: Value
            switch ValueDescriptor.descriptor(for: type).shape {
            case .bool: value = .bool(true)
            case .text: value = .text("0.1 0.25 0.9")
            case .textWithNumber: value = .text("running 1800000000.0")
            default: value = type == .heatingMode ? .number(1) : .number(3)
            }
            let item = try #require(EntityStorageItem(key: key, timestamp: Date(timeIntervalSinceReferenceDate: 5), value: value, origin: .homekit))
            let back = try JSONDecoder().decode(EntityStorageItem.self, from: try JSONEncoder().encode(item))
            #expect(back == item, "\(type)")
            #expect(back.value == value, "\(type)")
        }
    }

    @Test("A value kind that is not the kind of the entity fails to decode")
    func kindOfAnotherEntityFails() {
        let json = #"{"key":{"owner":{"id":"00000000-0000-0000-0000-0000000000F1","level":"function"},"type":"temperatureSensor"},"kind":"switcher","origin":"homekit","timestamp":1,"value":{"bool":{"_0":true}}}"#
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(EntityStorageItem.self, from: Data(json.utf8)) }
    }

    @Test("An unknown value kind fails to decode")
    func unknownKindFails() {
        let json = #"{"key":{"owner":{"id":"00000000-0000-0000-0000-0000000000F1","level":"function"},"type":"temperatureSensor"},"kind":"future","origin":"homekit","timestamp":1,"value":{"number":{"_0":1}}}"#
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(EntityStorageItem.self, from: Data(json.utf8)) }
    }

    @Test("Golden call envelope JSON")
    func goldenCall() throws {
        let callID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        let envelope = RemoteCallEnvelope(
            callID: callID,
            recipient: .homeEventReceiver,
            target: "some$mangled$thunk",
            arguments: [Data(#""Julian""#.utf8)]
        )
        let json = try encodeSorted(.call(envelope))
        // Arguments are Data → base64: "Julian" (with JSON quotes) == Ikp1bGlhbiI=
        #expect(json == #"{"call":{"_0":{"arguments":["Ikp1bGlhbiI="],"callID":"00000000-0000-0000-0000-000000000001","recipient":{"id":"home-event-receiver"},"target":"some$mangled$thunk"}}}"#)
    }

    @Test("Golden reply envelope JSON (success)")
    func goldenReplySuccess() throws {
        let callID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
        let json = try encodeSorted(.reply(ReplyEnvelope(callID: callID, result: Data("42".utf8), errorMessage: nil)))
        #expect(json == #"{"reply":{"_0":{"callID":"00000000-0000-0000-0000-000000000002","result":"NDI="}}}"#)
    }

    @Test("Golden reply envelope JSON (error)")
    func goldenReplyError() throws {
        let callID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000003"))
        let json = try encodeSorted(.reply(ReplyEnvelope(callID: callID, result: nil, errorMessage: "boom")))
        #expect(json == #"{"reply":{"_0":{"callID":"00000000-0000-0000-0000-000000000003","errorMessage":"boom"}}}"#)
    }

    @Test("Fixture JSON decodes (frozen contract)")
    func decodeFixture() throws {
        let fixture = #"{"call":{"_0":{"arguments":["Ikp1bGlhbiI="],"callID":"00000000-0000-0000-0000-000000000001","recipient":{"id":"home-event-receiver"},"target":"some$mangled$thunk"}}}"#
        let envelope = try JSONDecoder().decode(WireEnvelope.self, from: Data(fixture.utf8))
        guard case .call(let call) = envelope else {
            Issue.record("expected call envelope")
            return
        }
        #expect(call.recipient == .homeEventReceiver)
        #expect(call.target == "some$mangled$thunk")
        #expect(call.arguments == [Data(#""Julian""#.utf8)])
    }

    @Test("Older-shape fixture with unknown extra fields still parses (additive-only guard)")
    func decodeWithUnknownFields() throws {
        // Simulates a NEWER peer that added fields — this (older) side must tolerate them.
        let fixture = #"{"reply":{"_0":{"callID":"00000000-0000-0000-0000-000000000002","result":"NDI=","someFutureField":true}}}"#
        let envelope = try JSONDecoder().decode(WireEnvelope.self, from: Data(fixture.utf8))
        guard case .reply(let reply) = envelope else {
            Issue.record("expected reply envelope")
            return
        }
        #expect(reply.result == Data("42".utf8))
        #expect(reply.errorMessage == nil)
    }
}
