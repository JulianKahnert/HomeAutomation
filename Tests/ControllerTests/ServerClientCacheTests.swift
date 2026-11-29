//
//  ServerClientCacheTests.swift
//
//  The Controller keeps one server client until the address or the token changes.
//

@testable import Controller
import Foundation
import ServerClient
import Testing

@Suite("ServerClientCache")
struct ServerClientCacheTests {

    private let url = URL(string: "http://localhost:8080")!

    @Test("Same address and token give the same client")
    func sameConfigurationReusesClient() {
        let cache = ServerClientCache()
        let first = cache.client(url: url, authToken: "token")
        let second = cache.client(url: url, authToken: "token")
        #expect(first === second)
    }

    @Test("A changed address gives a new client and invalidates the old session")
    func changedURLBuildsNewClient() {
        let cache = ServerClientCache()
        let first = cache.client(url: url, authToken: "token")
        let second = cache.client(url: URL(string: "http://other:8080")!, authToken: "token")
        #expect(first !== second)
        #expect(first.isInvalidated)
        #expect(!second.isInvalidated)
    }

    @Test("A changed token gives a new client and invalidates the old session")
    func changedTokenBuildsNewClient() {
        let cache = ServerClientCache()
        let first = cache.client(url: url, authToken: "token")
        let second = cache.client(url: url, authToken: "other")
        #expect(first !== second)
        #expect(first.isInvalidated)
        #expect(!second.isInvalidated)
    }
}
