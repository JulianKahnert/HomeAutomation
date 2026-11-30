//
//  MatterAttributeReader.swift
//  Adapter
//

#if canImport(HomeKit) && canImport(Matter)
import Foundation
import HAHomeKitModels
import HomeKit
import Logging
import Matter
import Shared
import Synchronization

private let log = Logger(label: "MatterAttributeReader")

/// Reads one Matter attribute on request and answers it raw. What the attribute means (an Eve valve position, a
/// temperature offset, the clusters of an endpoint) is for the server's AdapterBridge.
///
/// Reads instead of subscribing: the home's Matter controller is an XPC proxy of `homed`, on which only
/// `MTRBaseDevice` reads are proven to work, and a subscription would take one of the few subscription
/// slots of a battery-powered Thread device on HomeKit's fabric for a value that moves slowly.
/// The server decides when to read, detects changes and keeps the error book; this type only reads.
struct MatterAttributeReader {
    /// A Thread device that is asleep or unreachable may never answer. One read stays within this limit, below
    /// `StarActorSystem`'s remote call timeout (30 s).
    static let readTimeout: Duration = .seconds(20)

    /// - Throws: ``MatterReadError`` when the home or the node is unknown, the device does not answer in time or
    ///   the answer is not a value the link carries.
    func read(_ address: MatterAttributeAddress, homes: [HMHome]) async throws -> RawValue? {
        guard let home = homes.first(where: { $0.uniqueIdentifier.uuidString == address.home }),
              let nodeID = UInt64(address.nodeID) else { throw MatterReadError.unknownNode }
        let controller = MTRDeviceController.sharedController(withID: home.matterControllerID as NSString,
                                                              xpcConnect: home.matterControllerXPCConnectBlock)
        let device = MTRBaseDevice(nodeID: NSNumber(value: nodeID), controller: controller)
        return try await readAttribute(device: device,
                                       endpointID: address.endpointID,
                                       clusterID: address.clusterID,
                                       attributeID: address.attributeID,
                                       timeout: Self.readTimeout)
    }
}

// MARK: - Matter reads

enum MatterReadError: Error, CustomStringConvertible {
    case unknownNode
    case timeout
    case noValue
    case unexpectedValue(String)

    var description: String {
        switch self {
        case .unknownNode:
            return "the home or the Matter node is unknown"
        case .timeout:
            return "no answer within \(MatterAttributeReader.readTimeout)"
        case .noValue:
            return "the read returned no attribute value"
        case .unexpectedValue(let value):
            return "unexpected attribute value \(value)"
        }
    }
}

extension MatterAttributeReader {
    /// Reads one attribute, failing after `timeout` when the device does not answer.
    private func readAttribute(device: MTRBaseDevice,
                               endpointID: UInt16,
                               clusterID: UInt32,
                               attributeID: UInt32,
                               timeout: Duration) async throws -> RawValue? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<RawValue?, any Error>) in
            let completion = ReadCompletion(continuation)
            completion.startTimeout(after: timeout)
            device.readAttributes(withEndpointID: NSNumber(value: endpointID),
                                  clusterID: NSNumber(value: clusterID),
                                  attributeID: NSNumber(value: attributeID),
                                  params: nil,
                                  queue: .global(qos: .utility)) { values, error in
                // Packed here, because the response dictionaries are not Sendable.
                completion.resume(with: Result {
                    if let error { throw error }
                    guard let value = values?.first else { throw MatterReadError.noValue }
                    if let attributeError = value[MTRErrorKey] as? NSError { throw attributeError }
                    return try Self.pack(value[MTRDataKey])
                })
            }
        }
    }

    /// A Matter data-value, e.g. `[type: UnsignedInteger, value: 71]`, as a raw value. Integers, booleans, strings
    /// and lists of them are carried; anything else is refused.
    static func pack(_ dataValue: Any?) throws -> RawValue? {
        guard let dictionary = dataValue as? [String: Any], let type = dictionary[MTRTypeKey] as? String else {
            throw MatterReadError.unexpectedValue(String(describing: dataValue))
        }
        switch type {
        case MTRNullValueType:
            return nil
        case MTRUnsignedIntegerValueType:
            guard let number = dictionary[MTRValueKey] as? NSNumber, number.uint64Value <= UInt64(Int64.max) else {
                throw MatterReadError.unexpectedValue(String(describing: dataValue))
            }
            return .int(Int64(number.uint64Value))
        case MTRSignedIntegerValueType:
            guard let number = dictionary[MTRValueKey] as? NSNumber else {
                throw MatterReadError.unexpectedValue(String(describing: dataValue))
            }
            return .int(number.int64Value)
        case MTRBooleanValueType:
            guard let number = dictionary[MTRValueKey] as? NSNumber else {
                throw MatterReadError.unexpectedValue(String(describing: dataValue))
            }
            return .bool(number.boolValue)
        case MTRUTF8StringValueType:
            guard let text = dictionary[MTRValueKey] as? String else {
                throw MatterReadError.unexpectedValue(String(describing: dataValue))
            }
            return .string(text)
        case MTRArrayValueType:
            guard let elements = dictionary[MTRValueKey] as? [[String: Any]] else {
                throw MatterReadError.unexpectedValue(String(describing: dataValue))
            }
            return .list(try elements.compactMap { try pack($0[MTRDataKey]) })
        default:
            throw MatterReadError.unexpectedValue(String(describing: dataValue))
        }
    }
}

/// Resumes a read's continuation exactly once: with the device's answer or with a timeout, whichever comes first.
private final class ReadCompletion: Sendable {
    private struct State {
        var continuation: CheckedContinuation<RawValue?, any Error>?
        var timeout: Task<Void, Never>?
    }

    private let state: Mutex<State>

    init(_ continuation: CheckedContinuation<RawValue?, any Error>) {
        state = Mutex(State(continuation: continuation))
    }

    func startTimeout(after duration: Duration) {
        let task = Task { [self] in
            do {
                try await Task.sleep(for: duration)
            } catch {
                return
            }
            resume(with: .failure(MatterReadError.timeout))
        }
        let isPending = state.withLock { state in
            state.timeout = task
            return state.continuation != nil
        }
        if !isPending {
            task.cancel()
        }
    }

    func resume(with result: Result<RawValue?, any Error>) {
        let (continuation, timeout) = state.withLock { state in
            let taken = (state.continuation, state.timeout)
            state.continuation = nil
            state.timeout = nil
            return taken
        }
        timeout?.cancel()
        continuation?.resume(with: result)
    }
}
#endif
