//
//  HealthCheck.swift
//
//
//  Created by Julian Kahnert on 01.07.24.
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HAModels
#if canImport(Glibc)
import Glibc
#endif

public struct HealthCheck: Automatable {
    public var isActive = true
    public let name: String
    public let url: URL
    /// Not part of the coded form: tests swap it so they do not hit DNS.
    var resolver: HostResolver = SystemHostResolver.resolve

    private enum CodingKeys: String, CodingKey {
        case isActive, name, url
    }
    public var recordsRuns: Bool { false }

    /// One long-lived session. A session per ping that gets invalidated after the request
    /// crashes the server on Linux (FoundationNetworking: "_MultiHandle deallocated with
    /// non-zero retain count"), so this one is created once and never invalidated.
    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirectDelegate(), delegateQueue: nil)

    public init(_ name: String, url: URL) {
        self.name = name
        self.url = url
    }

    init(_ name: String, url: URL, resolver: @escaping HostResolver) {
        self.init(name, url: url)
        self.resolver = resolver
    }

    public func shouldTrigger(with event: HomeEvent, using homeManager: HomeManagable) async throws -> Bool {
        guard case HomeEvent.time(_) = event else {
            return false
        }

        return true
    }

    public func execute(using homeManager: HomeManagable) async throws {
        // The URL comes from the (authenticated) config upload. Without this check the server
        // would act as a request proxy into the container network (`http://db:3306/`,
        // `http://cloudflared:2000/metrics`, cloud metadata endpoints, ...).
        try await Self.validate(url, resolver: resolver)
        let health = await homeManager.homeKitHealth()
        guard let request = Self.pingRequest(for: url, health: health) else {
            log.info("Skipping healthcheck ping", metadata: ["health": "\(health)"])
            return
        }
        if case .degraded(let reason) = health {
            log.warning("Reporting the server as degraded to the healthcheck", metadata: ["reason": "\(reason)"])
        }
        // Redirects are not followed: a public host could otherwise bounce the request to an
        // internal address after the validation.
        let (_, response) = try await Self.session.data(for: request)
        // Only the status is logged: the response body of an attacker-chosen URL must never
        // end up in the logs.
        let statusCode = (response as? HTTPURLResponse)?.statusCode
        log.debug("Healthcheck response status: \(statusCode.map(String.init) ?? "unknown")")
    }

    /// The healthchecks.io ping for `health`: the URL itself on success, `<url>/fail` with the
    /// reason as body when degraded (HomeKit, or a scheduled job that keeps failing), none while the health is still unknown (server start,
    /// adapter reconnect) so a short gap never raises an alert.
    static func pingRequest(for url: URL, health: HomeKitHealth) -> URLRequest? {
        var request: URLRequest
        switch health {
        case .healthy:
            request = URLRequest(url: url)
        case .unknown:
            return nil
        case .degraded(let reason):
            request = URLRequest(url: url.appending(path: "fail"))
            request.httpMethod = "POST"
            request.httpBody = Data(reason.utf8)
        }
        request.timeoutInterval = 30
        return request
    }

    // MARK: - URL validation

    public enum URLValidationError: Error, Equatable, CustomStringConvertible {
        case unsupportedScheme(String?)
        case missingHost
        case nonPublicHost(String)
        case unresolvableHost(String)

        public var description: String {
            switch self {
            case .unsupportedScheme(let scheme):
                return "HealthCheck URL must use https (got \(scheme ?? "no scheme"))"
            case .missingHost:
                return "HealthCheck URL has no host"
            case .nonPublicHost(let host):
                return "HealthCheck URL host '\(host)' is not a public host"
            case .unresolvableHost(let host):
                return "HealthCheck URL host '\(host)' could not be resolved"
            }
        }
    }

    /// Accepts only `https` URLs pointing at a public host name or address.
    ///
    /// Rejected: any other scheme, loopback/private/link-local/CGNAT IPv4 ranges, loopback,
    /// unique-local and link-local IPv6 addresses, `localhost`, `.local`/`.internal`/`.localhost`
    /// names and bare single-label names such as docker service names (`db`, `cloudflared`).
    public static func validate(_ url: URL) throws {
        guard url.scheme?.lowercased() == "https" else {
            throw URLValidationError.unsupportedScheme(url.scheme)
        }
        guard let host = url.host?.lowercased(), !host.isEmpty else {
            throw URLValidationError.missingHost
        }
        guard isPublicHost(host) else {
            throw URLValidationError.nonPublicHost(host)
        }
    }

    /// Resolves a host name to numeric address strings.
    public typealias HostResolver = @Sendable (String) async throws -> [String]

    /// Also resolves the host, which catches names pointing at private addresses and spellings only a resolver
    /// understands (`127.1`, `0x7f.1`).
    public static func validate(_ url: URL, resolver: HostResolver) async throws {
        try validate(url)
        guard let host = url.host?.lowercased() else { throw URLValidationError.missingHost }
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let addresses: [String]
        do {
            addresses = try await resolver(bare)
        } catch {
            throw URLValidationError.unresolvableHost(host)
        }
        guard !addresses.isEmpty else { throw URLValidationError.unresolvableHost(host) }
        guard addresses.allSatisfy({ isPublicHost($0) }) else {
            throw URLValidationError.nonPublicHost(host)
        }
    }

    static func isPublicHost(_ rawHost: String) -> Bool {
        var host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        // A trailing dot makes the name absolute ("localhost.", "db.") but is the same host.
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return false }

        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || host.hasSuffix(".internal") {
            return false
        }
        if let octets = ipv4Octets(host) {
            return isPublicIPv4(octets)
        }
        if host.contains(":") {
            return isPublicIPv6(host)
        }
        // Single-label names resolve inside the container network (docker service names).
        return host.contains(".")
    }

    private static func ipv4Octets(_ host: String) -> [UInt8]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        let octets = parts.compactMap { UInt8($0) }
        return octets.count == 4 ? octets : nil
    }

    private static func isPublicIPv4(_ octet: [UInt8]) -> Bool {
        switch (octet[0], octet[1]) {
        case (0, _), (10, _), (127, _):
            return false // "this" network, private, loopback
        case (100, 64...127):
            return false // carrier-grade NAT
        case (169, 254):
            return false // link-local (cloud metadata lives here)
        case (172, 16...31):
            return false // private
        case (192, 168):
            return false // private
        case (224...255, _):
            return false // multicast / reserved / broadcast
        default:
            return true
        }
    }

    private static func isPublicIPv6(_ host: String) -> Bool {
        let address = host.split(separator: "%").first.map(String.init) ?? host // strip zone id
        if address == "::" || address == "::1" { return false }
        if address.hasPrefix("::ffff:") { return false } // IPv4-mapped - treat as internal
        if address.hasPrefix("fc") || address.hasPrefix("fd") { return false } // unique local fc00::/7
        if address.hasPrefix("fe8") || address.hasPrefix("fe9") || address.hasPrefix("fea") || address.hasPrefix("feb") {
            return false // link-local fe80::/10
        }
        return true
    }
}

/// Refuses every redirect, so the request ends with the 3xx response.
private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// `getaddrinfo` based resolver (POSIX: Darwin and Linux).
enum SystemHostResolver {
    static func resolve(_ host: String) async throws -> [String] {
        try await Task.detached { try resolveBlocking(host) }.value
    }

    private struct ResolveError: Error { let code: Int32 }

    private static func resolveBlocking(_ host: String) throws -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        #if canImport(Glibc)
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #else
        hints.ai_socktype = SOCK_STREAM
        #endif
        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, nil, &hints, &result)
        guard status == 0, let first = result else { throw ResolveError(code: status) }
        defer { freeaddrinfo(first) }

        var addresses: [String] = []
        var current: UnsafeMutablePointer<addrinfo>? = first
        while let info = current {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(info.pointee.ai_addr, info.pointee.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                addresses.append(String(cString: buffer))
            }
            current = info.pointee.ai_next
        }
        return addresses
    }
}
