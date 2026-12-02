//
//  ThinAdapterTests.swift
//  HomeAutomationKitTests
//

@testable import Adapter
import Foundation
import HAHomeKitModels
import Testing

/// What stays of the adapter's own logic after ticket 005b: packing values for the link and keeping the list of
/// types the server wants subscribed.
struct ThinAdapterTests {
    private func defaults() throws -> UserDefaults {
        let name = "ThinAdapterTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test("Without a stored list the adapter subscribes to nothing")
    func noListNoSubscription() throws {
        #expect(SubscribedTypesStore(defaults: try defaults()).load().isEmpty)
    }

    @Test("The stored list survives a restart and compares in upper case")
    func listIsKept() throws {
        let defaults = try defaults()
        SubscribedTypesStore(defaults: defaults).save(SubscriptionList(types: ["0000006a-0000-1000-8000-0026bb765291", "E863F12E-079E-48FF-8F27-9C2605A29F52"]))

        let reloaded = SubscribedTypesStore(defaults: defaults).load()

        #expect(reloaded == ["0000006A-0000-1000-8000-0026BB765291", "E863F12E-079E-48FF-8F27-9C2605A29F52"])
    }

    @Test("A newer list replaces the older one")
    func newListReplaces() throws {
        let store = SubscribedTypesStore(defaults: try defaults())
        store.save(SubscriptionList(types: ["A", "B"]))
        store.save(SubscriptionList(types: ["C"]))
        #expect(store.load() == ["C"])
    }

    #if canImport(HomeKit)
    @Test("HomeKit's values are packed as they are, a bool only when it is one")
    func packing() {
        #expect(RawValue(homeKitValue: NSNumber(value: true)) == .bool(true))
        #expect(RawValue(homeKitValue: NSNumber(value: 1)) == .int(1))
        #expect(RawValue(homeKitValue: NSNumber(value: Int8(1))) == .int(1))
        #expect(RawValue(homeKitValue: NSNumber(value: 87)) == .int(87))
        #expect(RawValue(homeKitValue: NSNumber(value: 21.5)) == .double(21.5))
        #expect(RawValue(homeKitValue: NSNumber(value: Float(0.5))) == .double(0.5))
        #expect(RawValue(homeKitValue: "text") == .string("text"))
        #expect(RawValue(homeKitValue: Data([1, 2])) == .data(Data([1, 2])))
        #expect(RawValue(homeKitValue: nil) == nil)
        #expect(RawValue(homeKitValue: Date()) == nil)
    }

    @Test("A raw value goes back to HomeKit as the number it was")
    func unpacking() {
        #expect((RawValue.int(50).homeKitValue as? NSNumber) == NSNumber(value: 50))
        #expect((RawValue.double(21.5).homeKitValue as? NSNumber) == NSNumber(value: 21.5))
        #expect((RawValue.bool(true).homeKitValue as? NSNumber) == NSNumber(value: true))
        #expect((RawValue.string("x").homeKitValue as? String) == "x")
    }
    #endif
}
