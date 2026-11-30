//
//  GoldenThunkIDTests.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 26.07.26.
//
//  Freezes the `RemoteCallTarget.identifier` (mangled thunk name) contract.
//  The module name is part of the mangled name and thus part of the wire
//  format — renaming a module, actor, or distributed method breaks deployed
//  peers. This suite covers the test-target actors and the production
//  receiver actors in module `Adapter`.
//

import Adapter
import Foundation
import HAHomeKitModels
@testable import StarActorSystem
import Testing

struct GoldenThunkIDTests {

    /// Captures the wire `target` strings produced by calling each distributed
    /// method through the in-memory pair, then asserts them against frozen constants.
    @Test("Golden thunk IDs for test actors")
    func testActorThunkIDs() async throws {
        let client = StarActorSystem(name: "client", remoteCallTimeout: .seconds(5))
        let server = StarActorSystem(name: "server", remoteCallTimeout: .seconds(5))
        _ = server.makeActor(id: .greeter) { Greeter(actorSystem: server) }
        let (clientConnection, _) = await InMemoryWireConnection.makePair(client, server)
        let proxy = try Greeter.resolve(id: .greeter, using: client)

        _ = try await proxy.greet(name: "Julian")
        try await proxy.doNothing()
        try? await proxy.alwaysThrows()
        _ = try await proxy.slowEcho(1, delayMilliseconds: 0)
        _ = try await proxy.add(1, 2)

        let targets = try clientConnection.sentFrames.compactMap { frame -> String? in
            guard case .call(let call) = try JSONDecoder().decode(WireEnvelope.self, from: frame) else { return nil }
            return call.target
        }

        #expect(targets == [
            "$s20StarActorSystemTests7GreeterC5greet4nameS2S_tYaKFTE",
            "$s20StarActorSystemTests7GreeterC9doNothingyyYaKFTE",
            "$s20StarActorSystemTests7GreeterC12alwaysThrowsyyYaKFTE",
            "$s20StarActorSystemTests7GreeterC8slowEcho_17delayMillisecondsS2i_SitYaKFTE",
            "$s20StarActorSystemTests7GreeterC3addyS2i_SitYaKFTE"
        ])
    }

    /// Freezes the wire `target` strings of the production receiver methods.
    ///
    /// FROZEN CONTRACT: the module name `Adapter` (and the actor/method names +
    /// parameter types, including argument types from module `HAHomeKitModels`) are
    /// mangled into these identifiers. Renaming the module, the actors, the
    /// distributed methods, or their signatures changes the wire format and
    /// breaks already-deployed peers — if this test fails, that is the bug,
    /// not the constants.
    ///
    /// Re-frozen on purpose by ticket 005b (protocol version 4): the adapter link carries raw messages,
    /// `process(reports:)` instead of `process(event:)` and `write`, `addToScene`, `read` and `setSubscriptions`
    /// instead of `perform`, `getAllEntitiesLive`, `knownEntityIds`, `listThermostats` and `readThermostat`. The
    /// target of `homeKitInventory` changed with the move of `HomeKitInventory` into `HAHomeKitModels` (ticket 005a).
    @Test("Golden thunk IDs for Adapter receiver actors")
    func receiverActorThunkIDs() async throws {
        let adapterSystem = StarActorSystem(name: "adapter", remoteCallTimeout: .seconds(5))
        let serverSystem = StarActorSystem(name: "server", remoteCallTimeout: .seconds(5))

        let received = ReceivedReports()
        _ = serverSystem.makeActor(id: .homeEventReceiver) {
            HomeEventReceiver(report: { await received.append($0) }, actorSystem: serverSystem)
        }
        let fake = FakeHomeKitAdapter()
        _ = adapterSystem.makeActor(id: .homeKitCommandReceiver) {
            HomeKitCommandReceiver(actorSystem: adapterSystem, adapter: fake)
        }

        let (adapterConnection, serverConnection) = await InMemoryWireConnection.makePair(adapterSystem, serverSystem)
        let eventProxy = try HomeEventReceiver.resolve(id: .homeEventReceiver, using: adapterSystem)
        let commandProxy = try HomeKitCommandReceiver.resolve(id: .homeKitCommandReceiver, using: serverSystem)

        let address = HomeKitAddress(accessory: "A", service: "S", characteristic: "C")
        let report = RawReport(address: address,
                               type: "00000025-0000-1000-8000-0026BB765291",
                               value: .bool(true),
                               timestamp: Date(timeIntervalSince1970: 1000))
        let write = RawWrite(characteristic: "C", value: .int(50))
        let sceneEntry = RawSceneEntry(characteristic: "C", sceneName: "Night", value: .bool(false))
        let matter = RawReadRequest.matterAttribute(MatterAttributeAddress(home: "H",
                                                                           nodeID: "18446744073709551615",
                                                                           endpointID: 1,
                                                                           clusterID: 0x0201,
                                                                           attributeID: 0x0010))
        let subscriptions = SubscriptionList(types: ["00000025-0000-1000-8000-0026BB765291"])

        // adapter → server
        try await eventProxy.process(reports: [report])
        try await eventProxy.inventoryDidChange()
        // server → adapter
        try await commandProxy.write([write])
        try await commandProxy.addToScene(sceneEntry)
        let characteristicAnswer = try await commandProxy.read(.characteristic(address))
        let matterAnswer = try await commandProxy.read(matter)
        try await commandProxy.setSubscriptions(subscriptions)
        try await commandProxy.trigger(scene: "some scene")
        _ = try await commandProxy.homeKitInventory()

        // the messages arrive whole: the receiver on the other side got what was sent
        #expect(await received.reports == [report])
        #expect(await fake.writes == [write])
        #expect(await fake.sceneEntries == [sceneEntry])
        #expect(await fake.reads == [.characteristic(address), matter])
        #expect(await fake.subscriptions == subscriptions)
        #expect(characteristicAnswer == .list([.int(1), .string("x"), .data(Data([1, 2]))]))
        #expect(matterAnswer == nil)

        let adapterTargets = try targets(sentOver: adapterConnection)
        let serverTargets = try targets(sentOver: serverConnection)

        #expect(adapterTargets == [
            "$s7Adapter17HomeEventReceiverC7process7reportsySay15HAHomeKitModels9RawReportVG_tYaKFTE",
            "$s7Adapter17HomeEventReceiverC18inventoryDidChangeyyYaKFTE"
        ])
        #expect(serverTargets == [
            "$s7Adapter22HomeKitCommandReceiverC5writeyySay06HAHomeC6Models8RawWriteVGYaKFTE",
            "$s7Adapter22HomeKitCommandReceiverC10addToSceneyy06HAHomeC6Models03RawH5EntryVYaKFTE",
            "$s7Adapter22HomeKitCommandReceiverC4ready06HAHomeC6Models8RawValueOSgAE0I11ReadRequestOYaKFTE",
            "$s7Adapter22HomeKitCommandReceiverC4ready06HAHomeC6Models8RawValueOSgAE0I11ReadRequestOYaKFTE",
            "$s7Adapter22HomeKitCommandReceiverC16setSubscriptionsyy06HAHomeC6Models16SubscriptionListVYaKFTE",
            "$s7Adapter22HomeKitCommandReceiverC7trigger5sceneySS_tYaKFTE",
            "$s7Adapter22HomeKitCommandReceiverC04homeC9Inventory06HAHomeC6Models0bcG0VyYaKFTE"
        ])
    }

    /// Extracts the `target` of every `.call` frame sent over `connection`.
    private func targets(sentOver connection: InMemoryWireConnection) throws -> [String] {
        try connection.sentFrames.compactMap { frame -> String? in
            guard case .call(let call) = try JSONDecoder().decode(WireEnvelope.self, from: frame) else { return nil }
            return call.target
        }
    }
}

/// The reports the receiver on the server's side was given.
private actor ReceivedReports {
    private(set) var reports: [RawReport] = []
    func append(_ new: [RawReport]) { reports += new }
}

/// Minimal `HomeKitAdapterable` fake — the thunk test only needs the calls to
/// execute and to see what arrived, not real HomeKit behavior.
private actor FakeHomeKitAdapter: HomeKitAdapterable {
    private(set) var writes: [RawWrite] = []
    private(set) var sceneEntries: [RawSceneEntry] = []
    private(set) var reads: [RawReadRequest] = []
    private(set) var subscriptions: SubscriptionList?

    func write(_ writes: [RawWrite]) async throws { self.writes += writes }
    func addToScene(_ entry: RawSceneEntry) async throws { sceneEntries.append(entry) }
    func read(_ request: RawReadRequest) async throws -> RawValue? {
        reads.append(request)
        if case .characteristic = request { return .list([.int(1), .string("x"), .data(Data([1, 2]))]) }
        return nil
    }
    func setSubscriptions(_ list: SubscriptionList) async throws { subscriptions = list }
    func trigger(scene sceneName: String) async throws {}
    func homeKitInventory() async -> HomeKitInventory { HomeKitInventory(homes: []) }
}
