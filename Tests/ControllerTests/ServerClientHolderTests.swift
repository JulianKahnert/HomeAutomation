//
//  ServerClientHolderTests.swift
//
//  The Controller keeps one server client until the address or the token changes.
//

@testable import Controller
import Foundation
import ServerClient
import Testing

@Suite("ServerClientHolder")
struct ServerClientHolderTests {

    private let url = URL(string: "http://localhost:8080")!

    @Test("Same address and token give the same client")
    func sameConfigurationReusesClient() {
        let holder = ServerClientHolder()
        let first = holder.client(url: url, authToken: "token")
        let second = holder.client(url: url, authToken: "token")
        #expect(first === second)
    }

    @Test("A changed address gives a new client and invalidates the old session")
    func changedURLBuildsNewClient() {
        let holder = ServerClientHolder()
        let first = holder.client(url: url, authToken: "token")
        let second = holder.client(url: URL(string: "http://other:8080")!, authToken: "token")
        #expect(first !== second)
        #expect(first.isInvalidated)
        #expect(!second.isInvalidated)
    }

    @Test("A changed token gives a new client and invalidates the old session")
    func changedTokenBuildsNewClient() {
        let holder = ServerClientHolder()
        let first = holder.client(url: url, authToken: "token")
        let second = holder.client(url: url, authToken: "other")
        #expect(first !== second)
        #expect(first.isInvalidated)
        #expect(!second.isInvalidated)
    }
}
