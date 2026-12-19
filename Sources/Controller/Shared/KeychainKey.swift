//
//  KeychainKey.swift
//  ControllerFeatures
//
//  Custom SharedKey implementation backed by the iOS/macOS Keychain.
//  Survives app reinstalls and stores credentials securely.
//

#if canImport(Security)
import Foundation
import Shared
import Sharing
#if os(iOS)
import UIKit
#endif

// MARK: - SharedReaderKey Extension

extension SharedReaderKey {
    /// Creates a shared key that persists a string value in the Keychain.
    public static func keychain(
        _ key: String
    ) -> Self where Self == KeychainKey<String> {
        KeychainKey(key: key)
    }

    /// Creates a shared key that persists a URL value in the Keychain.
    public static func keychain(
        _ key: String
    ) -> Self where Self == KeychainKey<URL> {
        KeychainKey(key: key)
    }
}

// MARK: - KeychainKey

public struct KeychainKey<Value: Sendable>: SharedKey {
    private let key: String
    private let encode: @Sendable (Value) -> String?
    private let decode: @Sendable (String) -> Value?

    public var id: KeychainKeyID {
        KeychainKeyID(key: key)
    }

    public func load(context: LoadContext<Value>, continuation: LoadContinuation<Value>) {
        let value: Value?
        if let raw = KeychainHelper.readString(key) {
            value = decode(raw)
        } else {
            value = nil
        }
        continuation.resume(with: .success(value))
    }

    /// Reads the item again when the device was unlocked for the first time after a restart and on every return to
    /// the foreground.
    ///
    /// The items are `kSecAttrAccessibleAfterFirstUnlock`: a process the system starts in the background before that
    /// first unlock (a Live Activity push right after a restart of the phone) reads nothing, and `load` answers the
    /// default. Without the second read the app keeps that default (`http://localhost:8080`, no token) until it is
    /// terminated, and every request of it fails. Only a value that can be read is handed on; an item that is still
    /// unreadable or missing changes nothing.
    public func subscribe(
        context: LoadContext<Value>,
        subscriber: SharedSubscriber<Value>
    ) -> SharedSubscription {
        #if os(iOS)
        let key = key
        let decode = decode
        // The observers run on the thread that posts (the main thread), so the value is back before the scene becomes active.
        nonisolated(unsafe) let observers = [UIApplication.protectedDataDidBecomeAvailableNotification,
                                             UIApplication.willEnterForegroundNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                guard let raw = KeychainHelper.readString(key), let value = decode(raw) else { return }
                subscriber.yield(value)
            }
        }
        return SharedSubscription {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
        }
        #else
        return SharedSubscription {}
        #endif
    }

    public func save(_ value: Value, context: SaveContext, continuation: SaveContinuation) {
        if let raw = encode(value) {
            KeychainHelper.writeString(key, value: raw)
        }
        continuation.resume()
    }
}

// MARK: - Initializers

extension KeychainKey where Value == String {
    init(key: String) {
        self.key = key
        self.encode = { $0 }
        self.decode = { $0 }
    }
}

extension KeychainKey where Value == URL {
    init(key: String) {
        self.key = key
        self.encode = { $0.absoluteString }
        self.decode = { URL(string: $0) }
    }
}

// MARK: - ID & Description

public struct KeychainKeyID: Hashable {
    fileprivate let key: String
}

extension KeychainKey: CustomStringConvertible {
    public var description: String {
        ".keychain(\(String(reflecting: key)))"
    }
}
#endif
