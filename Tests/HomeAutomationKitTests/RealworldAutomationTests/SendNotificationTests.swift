//
//  SendNotificationTests.swift
//  HomeAutomationKitTests
//

import Foundation
@testable import HAImplementations
import HAModels
import Testing

@Suite("SendNotification automation")
@HomeManagerActor
struct SendNotificationTests {
    private let windowA = WindowContactSensor(query: .init(room: "Kitchen", device: "Window A"))
    private let windowB = WindowContactSensor(query: .init(room: "Kitchen", device: "Window B"))
    private let homeManager = MockHomeAdapter()
    private let fireplaceKey = testFireplaceRoom.stateQuery.testKey

    init() {
        homeManager.register(windowA, windowB)
    }

    private func automation() -> SendNotification {
        SendNotification("fireplace-window",
                         when: .all([.isOn(testFireplaceRoom), .any([.isOpen(windowA), .isOpen(windowB)])]),
                         title: "Kamin an, Fenster offen",
                         message: "Bitte Fenster schließen")
    }

    /// Stores the state and returns the report of it.
    @discardableResult
    private func set(window: WindowContactSensor, open: Bool) -> HomeEvent {
        let item = EntityStorageItem(key: window.contactSensorQuery.testKey, isContactOpen: open)
        homeManager.storageItems.append(item)
        return .change(entity: item)
    }

    @discardableResult
    private func setFireplace(isOn: Bool) -> HomeEvent {
        let item = EntityStorageItem(key: fireplaceKey, isFireplaceOn: isOn)
        homeManager.storageItems.append(item)
        return .change(entity: item)
    }

    @Test("Fireplace switched on while a window is open triggers")
    func fireplaceOnWindowOpen() async throws {
        set(window: windowA, open: true)
        let event = setFireplace(isOn: true)

        #expect(try await automation().shouldTrigger(with: event, using: homeManager))
    }

    @Test("Window opened while the fireplace is on triggers")
    func windowOpensWhileFireplaceOn() async throws {
        setFireplace(isOn: true)
        let event = set(window: windowB, open: true)

        #expect(try await automation().shouldTrigger(with: event, using: homeManager))
    }

    @Test("A second window opened while the first is open triggers again")
    func secondWindow() async throws {
        setFireplace(isOn: true)
        set(window: windowA, open: true)
        let event = set(window: windowB, open: true)

        #expect(try await automation().shouldTrigger(with: event, using: homeManager))
    }

    @Test("A window that closes does not trigger, even with another one open")
    func windowCloses() async throws {
        setFireplace(isOn: true)
        set(window: windowA, open: true)
        let event = set(window: windowB, open: false)

        #expect(try await !automation().shouldTrigger(with: event, using: homeManager))
    }

    @Test("A stale open report does not trigger when a newer closed state is stored")
    func staleReport() async throws {
        setFireplace(isOn: true)
        let stale = EntityStorageItem(key: windowA.contactSensorQuery.testKey, timestamp: Date().addingTimeInterval(-60), isContactOpen: true)
        homeManager.storageItems.append(EntityStorageItem(key: windowA.contactSensorQuery.testKey, timestamp: Date(), isContactOpen: false))

        #expect(try await !automation().shouldTrigger(with: .change(entity: stale), using: homeManager))
    }

    @Test("Fireplace switched off does not trigger")
    func fireplaceOff() async throws {
        set(window: windowA, open: true)
        let event = setFireplace(isOn: false)

        #expect(try await !automation().shouldTrigger(with: event, using: homeManager))
    }

    @Test("Fireplace on and windows closed does not trigger")
    func allWindowsClosed() async throws {
        set(window: windowA, open: false)
        let event = setFireplace(isOn: true)

        #expect(try await !automation().shouldTrigger(with: event, using: homeManager))
    }

    @Test("A window opening while the fireplace is off does not trigger")
    func windowOpensFireplaceOff() async throws {
        let event = set(window: windowA, open: true)

        #expect(try await !automation().shouldTrigger(with: event, using: homeManager))
    }

    @Test("Other events and unrelated changes do not trigger")
    func otherEvents() async throws {
        setFireplace(isOn: true)
        set(window: windowA, open: true)
        let unrelated = EntityStorageItem(key: testKey(placeId: "Keller", name: "Anderer", characteristicsName: nil, characteristic: .temperatureSensor),
                                          temperatureInC: Measurement(value: 30, unit: .celsius))

        let events: [HomeEvent] = [.change(entity: unrelated), .time(date: Date()), .sunrise(testHome), .sunset(testHome), .serverStarted, .configDeployed]
        for event in events {
            #expect(try await !automation().shouldTrigger(with: event, using: homeManager))
        }
    }

    @Test("The push carries title, message and the automation name as id")
    func sendsPush() async throws {
        try await automation().execute(using: homeManager)

        let push = try #require(homeManager.sentNotifications.first)
        #expect(push.title == "Kamin an, Fenster offen")
        #expect(push.message == "Bitte Fenster schließen")
        #expect(push.id == "send-notification|fireplace-window")
        #expect(push.category == nil)
    }

    @Test("The condition survives the configuration JSON and its queries are found")
    func codable() throws {
        let decoded = try JSONDecoder().decode(AnyAutomation.self, from: JSONEncoder().encode(AnyAutomation.create(from: automation())))

        let result = try #require(decoded.automation as? SendNotification)
        #expect(result.name == "fireplace-window")
        #expect(Set(result.getQueries()) == [testFireplaceRoom.stateQuery, windowA.contactSensorQuery, windowB.contactSensorQuery])
    }
}
