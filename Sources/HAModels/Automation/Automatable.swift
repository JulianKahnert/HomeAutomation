//
//  Automatable.swift
//  
//
//  Created by Julian Kahnert on 02.07.24.
//

import Logging

/// How an automation's lane treats a trigger while a run is going.
public enum LanePolicy: Sendable {
    /// The new run cancels the one still going (the newest intent wins); waiting changes of one entity collapse
    /// to the newest. The default.
    case supersede
    /// A trigger during a run is dropped, because the run must not be cut (the database upkeep); changes collapse.
    case skipWhileRunning
    /// The lane waits for each run to end before it checks the next event, so every trigger runs to its end in
    /// order and no change collapses (projections).
    case runEach
}

/// A protocol that describes an automated process.
/// Any object conforming to this protocol can execute actions based on specific triggers,
/// such as sensors or other entities.
///
/// **Attention:** All new scenes must also be added to `AnyAutomation`.
public protocol Automatable: Sendable, Codable {

    /// Activate/deactive this automation.
    var isActive: Bool { get set }

    /// The unique name of the automation.
    var name: String { get }

    /// Determines if the given event should trigger this automation.
    ///
    /// - Parameters:
    ///   - event: The event that is to be evaluated.
    ///   - homeManager: An instance of HomeManagable providing the current state or context of the home system.
    /// - Returns: A Boolean value indicating whether the event should trigger the automation.
    /// - Throws: An error if something goes wrong during the evaluation.
    func shouldTrigger(with event: HomeEvent, using homeManager: HomeManagable) async throws -> Bool

    /// Executes the defined automation process.
    ///
    /// - Parameter homeManager: An instance of HomeManagable providing the current state or context of the home system.
    /// - Throws: An error if something goes wrong during the execution.
    func execute(using homeManager: HomeManagable) async throws

    /// Whether `AutomationService` records an `AutomationRun` per execution. Off for automations
    /// that trigger every minute, which would flood the run history.
    var recordsRuns: Bool { get }

    /// How the automation's lane treats a trigger while a run is going, and whether its changes collapse.
    var lanePolicy: LanePolicy { get }

    /// Extra detail appended to the generic trigger summary, e.g. the sensor value that decided it.
    func triggerSummary(for event: HomeEvent, using homeManager: HomeManagable) async -> String?
}

public extension Automatable {
    var recordsRuns: Bool { true }

    var lanePolicy: LanePolicy { .supersede }

    func triggerSummary(for event: HomeEvent, using homeManager: HomeManagable) async -> String? { nil }

    var log: Logger {
        Logger(label: String(describing: Self.self))
    }

    /// Every place the automation names, found in its stored properties (also in device classes, collections and
    /// optionals). The deploy check resolves each once; a query without a hit refuses the deploy (ADR-009).
    func getQueries() -> [FunctionQuery] {
        FunctionQuery.all(in: self)
    }

    /// The queries worth showing for this automation: `getQueries()` without duplicates and
    /// without battery sensors, which devices carry but no automation reads.
    var involvedQueries: [FunctionQuery] {
        var seen = Set<FunctionQuery>()
        return getQueries().filter { $0.kind != .batterySensor && seen.insert($0).inserted }
    }
}

public extension FunctionQuery {
    /// Every query in the stored properties of `object`, also in the base classes of a device class, in collections,
    /// dictionaries and optionals.
    static func all(in object: Any) -> [FunctionQuery] {
        if let query = object as? FunctionQuery { return [query] }
        return find(in: object, maxDepth: 20)
    }
}

private extension FunctionQuery {
    private static func find(in object: Any, maxDepth: Int) -> [FunctionQuery] {
        // If the maximum depth is reached, stop recursion
        guard maxDepth > 0 else {
            return []
        }

        var queries: [FunctionQuery] = []
        let mirror = Mirror(reflecting: object)

        // Devices are subclasses (`EveMotion: MotionSensorDevice`) whose ids live in the base
        // class, and `Mirror` lists those only via `superclassMirror`.
        var children = Array(mirror.children)
        var superclassMirror = mirror.superclassMirror
        while let current = superclassMirror {
            children.append(contentsOf: current.children)
            superclassMirror = current.superclassMirror
        }

        for child in children {
            let reflectedChild = Mirror(reflecting: child.value)

            switch reflectedChild.displayStyle {

            case .class, .struct:
                // Recursively search for UUIDs in classes and structs
                queries.append(contentsOf: find(in: child.value, maxDepth: maxDepth - 1))

            case .collection:
                // Recursively search for UUIDs in collections (e.g., Arrays, Sets)
                for element in reflectedChild.children {
                    queries.append(contentsOf: find(in: element.value, maxDepth: maxDepth - 1))
                }

            case .dictionary:
                // Recursively search for UUIDs in both keys and values in dictionaries
                for element in reflectedChild.children {
                    guard let (key, value) = element.value as? (Any, Any) else {
                        assertionFailure()
                        continue
                    }
                    queries.append(contentsOf: find(in: key, maxDepth: maxDepth - 1))
                    queries.append(contentsOf: find(in: value, maxDepth: maxDepth - 1))
                }

            case .enum:
                // The payload of an enum case, e.g. a condition tree
                queries.append(contentsOf: find(in: child.value, maxDepth: maxDepth - 1))

            case .tuple:
                for element in reflectedChild.children {
                    queries.append(contentsOf: find(in: element.value, maxDepth: maxDepth - 1))
                    if let query = element.value as? FunctionQuery {
                        queries.append(query)
                    }
                }

            case .optional:
                // Unwrap optional and recursively search if there's a value
                if let unwrappedValue = reflectedChild.children.first?.value {
                    queries.append(contentsOf: find(in: unwrappedValue, maxDepth: maxDepth - 1))
                }

            default:
                // Handle other types (e.g., enums, tuples, etc.) - do nothing by default
                break
            }

            // Check if the current value is a FunctionQuery
            if let query = child.value as? FunctionQuery {
                queries.append(query)
            }
        }

        return queries
    }
}
