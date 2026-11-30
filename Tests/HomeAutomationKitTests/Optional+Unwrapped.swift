//
//  Optional+Unwrapped.swift
//  HomeAutomationKitTests
//
//  A copy of the helper in the other test targets: they cannot import each other's support files.
//

extension Optional {
    /// Unwraps like `!` and traps like it on `nil`, with a message: a `nil` in a test is a broken fixture.
    var unwrapped: Wrapped {
        switch self {
        case .some(let value): return value
        case .none: preconditionFailure("Unexpectedly found nil while unwrapping an Optional<\(Wrapped.self)>")
        }
    }
}
