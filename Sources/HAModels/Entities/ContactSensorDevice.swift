//
//  ContactSensorDevice.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 13.02.25.
//

import Foundation
import Shared

open class ContactSensorDevice: Codable, @unchecked Sendable, Log {
    public let contactSensorQuery: FunctionQuery
    public let batterySensorQuery: FunctionQuery?

    public init(contactSensorQuery: FunctionQuery, batterySensorQuery: FunctionQuery?) {
        self.contactSensorQuery = contactSensorQuery
        self.batterySensorQuery = batterySensorQuery
    }

    /// Whether the contact is open: any contact that fits the query counts, a contact without a known state does not.
    /// - Throws: when no contact that fits has a state.
    public func isContactOpen(with homeManager: HomeManagable) async throws -> Bool {
        let items = await homeManager.getCurrentEntities(matching: contactSensorQuery)
        guard !items.isEmpty else { throw OptionalError.notFound }
        var isOpen = false
        for item in items where try item.isContactOpen.get(with: log) { isOpen = true }
        return isOpen
    }

}
