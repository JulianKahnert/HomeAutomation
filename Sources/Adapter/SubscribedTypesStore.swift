//
//  SubscribedTypesStore.swift
//  Adapter
//

import Foundation
import HAHomeKitModels
import Logging

private let log = Logger(label: "SubscribedTypesStore")

// `UserDefaults` is thread safe, but this SDK does not mark it `Sendable`; the store only reads and writes one key of it.
/// The last list of characteristic types the server wants subscribed, kept in the app's defaults (the store
/// `@AppStorage` uses) so the adapter subscribes right at its start, before the server has spoken. Without a stored
/// list the adapter subscribes to nothing.
public struct SubscribedTypesStore: @unchecked Sendable {
    public static let key = "SubscribedCharacteristicTypes"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The stored types as upper case UUID text; empty when the server never sent a list.
    public func load() -> Set<String> {
        guard let data = defaults.data(forKey: Self.key) else { return [] }
        do {
            return Set(try JSONDecoder().decode(SubscriptionList.self, from: data).types.map { $0.uppercased() })
        } catch {
            log.error("The stored subscription list is unreadable, subscribing to nothing", metadata: ["error": "\(error)"])
            return []
        }
    }

    public func save(_ list: SubscriptionList) {
        do {
            defaults.set(try JSONEncoder().encode(list), forKey: Self.key)
        } catch {
            log.error("The subscription list could not be stored", metadata: ["error": "\(error)"])
        }
    }
}
