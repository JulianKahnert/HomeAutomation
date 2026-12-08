//
//  CoreCommandError+Http.swift
//  HomeAutomationServer
//

import HAApplicationLayer
import HAModels
import HTTPTypes
import OpenAPIRuntime
import Vapor

/// How a command that did not run to its end answers: one place for the OpenAPI routes (through
/// `ErrorHandlingMiddleware`) and the Vapor route `POST /config` (through `AbortError`).
extension CoreCommandError: AbortError, HTTPResponseConvertible {
    public var status: HTTPResponseStatus {
        switch self {
        case .timedOut, .dropped: return .serviceUnavailable
        case .unmatchedQueries, .duplicateNames: return .unprocessableEntity
        case .stateUnreadable: return .internalServerError
        case .storedConfigIncomplete: return .conflict
        }
    }

    public var reason: String {
        switch self {
        case .timedOut: return "The server core did not answer in time; the command is still handled"
        case .dropped: return "The server core is not running; the command was not handled"
        case .unmatchedQueries(let missing): return "Validation failed - No device fits these queries: \(missing.map(\.description).joined(separator: "; "))"
        case .duplicateNames(let names): return "Validation failed - Automation names must be unique, duplicated: \(names.joined(separator: ", "))"
        case .stateUnreadable: return "The state that was just set cannot be read back"
        case .storedConfigIncomplete: return "Stored configuration incomplete, deploy to fix"
        }
    }

    public var httpStatus: HTTPTypes.HTTPResponse.Status {
        .init(code: Int(status.code))
    }
}
