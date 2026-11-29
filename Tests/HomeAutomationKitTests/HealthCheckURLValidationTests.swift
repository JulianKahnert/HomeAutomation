//
//  HealthCheckURLValidationTests.swift
//  HomeAutomationKit
//

import Foundation
@testable import HAImplementations
import Testing

struct HealthCheckURLValidationTests {

    @Test("Public https URLs are accepted", arguments: [
        "https://example.com/ping/00000000-0000-0000-0000-000000000000",
        "https://example.org/",
        "https://8.8.8.8/ping",
        "https://[2001:db8::1]/ping",
        "https://sub.domain.example:8443/path?x=1"
    ])
    func acceptsPublicHTTPS(urlString: String) throws {
        let url = try #require(URL(string: urlString))
        #expect(throws: Never.self) { try HealthCheck.validate(url) }
    }

    @Test("Non-https schemes are rejected", arguments: [
        "http://example.com/x",
        "ftp://example.org/",
        "file:///etc/passwd",
        "gopher://example.org/"
    ])
    func rejectsOtherSchemes(urlString: String) throws {
        let url = try #require(URL(string: urlString))
        #expect(throws: HealthCheck.URLValidationError.self) { try HealthCheck.validate(url) }
    }

    @Test("Internal hosts are rejected", arguments: [
        "https://localhost/",
        "https://127.0.0.1/",
        "https://10.0.0.5/",
        "https://172.16.0.1/",
        "https://172.31.255.254/",
        "https://192.168.1.3:8080/",
        "https://169.254.169.254/latest/meta-data/",
        "https://100.64.0.1/",
        "https://0.0.0.0/",
        "https://db:3306/",
        "https://cloudflared:2000/metrics",
        "https://printer.local/",
        "https://service.internal/",
        "https://app.localhost/",
        "https://[::1]/",
        "https://[fd12:3456::1]/",
        "https://[fe80::1]/",
        "https://[::ffff:10.0.0.1]/"
    ])
    func rejectsInternalHosts(urlString: String) throws {
        let url = try #require(URL(string: urlString))
        #expect(throws: HealthCheck.URLValidationError.self) { try HealthCheck.validate(url) }
    }

    @Test("Boundary addresses next to private ranges are public")
    func boundaries() {
        #expect(HealthCheck.isPublicHost("172.15.255.255"))
        #expect(HealthCheck.isPublicHost("172.32.0.1"))
        #expect(HealthCheck.isPublicHost("100.63.255.255"))
        #expect(HealthCheck.isPublicHost("100.128.0.1"))
        #expect(HealthCheck.isPublicHost("192.169.0.1"))
        #expect(HealthCheck.isPublicHost("11.0.0.1"))
        #expect(!HealthCheck.isPublicHost("224.0.0.1"))
        #expect(!HealthCheck.isPublicHost("255.255.255.255"))
    }

    // MARK: - Resolver based validation

    private func stub(_ addresses: [String]) -> HealthCheck.HostResolver {
        { _ in addresses }
    }

    @Test("A host name resolving to a non-public address is refused", arguments: [
        ["10.0.0.5"], ["127.0.0.1"], ["::1"], ["8.8.8.8", "192.168.1.2"], ["::ffff:10.0.0.1"], []
    ])
    func refusesPrivateResolution(addresses: [String]) async throws {
        let url = try #require(URL(string: "https://rebind.example.com/ping"))
        await #expect(throws: HealthCheck.URLValidationError.self) {
            try await HealthCheck.validate(url, resolver: stub(addresses))
        }
    }

    @Test("Odd spellings of local addresses are refused", arguments: [
        "https://localhost./", "https://db./", "https://127.1/", "https://2130706433/",
        "https://0x7f.1/", "https://0177.0.0.1/", "https://10.1/", "https://[::1]/"
    ])
    func refusesOddSpellings(urlString: String) async throws {
        let url = try #require(URL(string: urlString))
        // The resolver understands these spellings and answers with the loopback address.
        await #expect(throws: HealthCheck.URLValidationError.self) {
            try await HealthCheck.validate(url, resolver: stub(["127.0.0.1"]))
        }
    }

    @Test("A resolver failure refuses the URL")
    func refusesUnresolvable() async throws {
        struct Failure: Error {}
        let url = try #require(URL(string: "https://example.com/"))
        await #expect(throws: HealthCheck.URLValidationError.unresolvableHost("example.com")) {
            try await HealthCheck.validate(url, resolver: { _ in throw Failure() })
        }
    }

    @Test("A public target passes with public resolved addresses")
    func acceptsPublicResolution() async throws {
        let url = try #require(URL(string: "https://example.com/ping"))
        try await HealthCheck.validate(url, resolver: stub(["93.184.216.34", "2606:2800:220:1::1"]))
    }

    @Test("The trailing dot is the same host")
    func trailingDot() {
        #expect(!HealthCheck.isPublicHost("localhost."))
        #expect(!HealthCheck.isPublicHost("db."))
        #expect(HealthCheck.isPublicHost("example.com."))
    }

    @Test("execute refuses a rebinding host before any request")
    func executeRefuses() async throws {
        let url = try #require(URL(string: "https://rebind.example.com/ping"))
        let check = HealthCheck("c", url: url, resolver: stub(["10.0.0.5"]))
        await #expect(throws: HealthCheck.URLValidationError.self) {
            try await check.execute(using: await MockHomeAdapter())
        }
    }
}
