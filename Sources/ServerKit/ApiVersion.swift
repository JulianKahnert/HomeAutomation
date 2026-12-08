//
//  ApiVersion.swift
//  HomeAutomationServer
//

import Foundation
import OpenAPIRuntime
import Vapor

/// The version of the HTTP contract (`openapi.yaml`), sent as `X-API-Version` with every response so the app can tell a
/// server that is too old or too new. It goes up with every change an app of the previous version cannot read.
///
/// 2: the generic `POST /history/query`, `GET /properties`, `GET /homes`, `GET /heating/rooms` and `GET /journal/commands`
/// replaced the domain-shaped heating and history reads.
enum ApiVersion {
    static let current = 2
    static let header = "X-API-Version"
}

/// Adds `X-API-Version` to every response, errors and refusals included: it is the outermost middleware, outside the
/// error middleware that turns a thrown error into a response.
struct ApiVersionMiddleware: AsyncMiddleware {
    func respond(to request: Request, chainingTo next: AsyncResponder) async throws -> Response {
        let response = try await next.respond(to: request)
        response.headers.replaceOrAdd(name: ApiVersion.header, value: String(ApiVersion.current))
        return response
    }
}

/// Writes dates with fractional seconds (a history needs them to order changes inside one second) and reads both forms.
struct FractionalDateTranscoder: DateTranscoder {
    func encode(_ date: Date) throws -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    func decode(_ dateString: String) throws -> Date {
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(dateString) { return date }
        return try Date.ISO8601FormatStyle().parse(dateString)
    }
}

/// A weak `ETag` for `GET /heating/rooms` and the 304 for a request that already has it. The tag is a hash of the answer, so it
/// changes with a deploy, a renamed device or another time zone. Done here, not in the generated handler, because the
/// generator percent-encodes header values (`W%2F%22...`), which is no entity tag.
struct ConditionalGetMiddleware: AsyncMiddleware {
    static let path = "/heating/rooms"

    func respond(to request: Request, chainingTo next: AsyncResponder) async throws -> Response {
        let response = try await next.respond(to: request)
        guard request.method == .GET, request.url.path == Self.path, response.status == .ok,
              let body = try await response.body.collect(on: request.eventLoop).get() else { return response }
        // The body of a generated answer is a stream that can be read once: put the collected bytes back.
        response.body = .init(buffer: body)
        let etag = "W/\"\(Self.fingerprint(of: Data(body.readableBytesView)))\""
        if request.headers.first(name: .ifNoneMatch) == etag {
            let notModified = Response(status: .notModified)
            notModified.headers.replaceOrAdd(name: .eTag, value: etag)
            return notModified
        }
        response.headers.replaceOrAdd(name: .eTag, value: etag)
        return response
    }

    /// FNV-1a over the bytes, in hex: the same answer gives the same value in every process.
    static func fingerprint(of data: Data) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }
}
