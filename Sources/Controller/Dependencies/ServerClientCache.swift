//
//  ServerClientCache.swift
//

import Foundation
import ServerClient
import Synchronization

/// Keeps one `ServerClient` (and its connection) for a server address and token. A changed address or token builds a
/// new client and invalidates the old session, so no request goes to the old server.
final class ServerClientCache: Sendable {
    private struct Entry {
        let url: URL
        let authToken: String
        let client: ServerClient
    }

    // A Mutex because the check and the swap of the entry must be one step, whichever task asks for the client.
    private let entry = Mutex<Entry?>(nil)

    func client(url: URL, authToken: String) -> ServerClient {
        entry.withLock { current in
            if let current, current.url == url, current.authToken == authToken {
                return current.client
            }
            current?.client.invalidate()
            let client = ServerClient(url: url, authToken: authToken)
            current = Entry(url: url, authToken: authToken, client: client)
            return client
        }
    }
}
