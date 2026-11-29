//
//  SceneActionDecision.swift
//  Adapter
//

import Foundation

/// What an upsert of one entity into a scene has to do with the actions the scene already holds for it.
///
/// A pure function of the existing actions and the new target, so all three cases are tested without HomeKit.
enum SceneActionDecision<ActionID: Equatable>: Equatable {
    /// An action with the same target exists: HomeKit stays untouched.
    case keep
    /// An action with another target exists: remove it, add the newly built one.
    case replace(ActionID)
    /// No action exists for the entity: add the newly built one.
    case add

    /// - Parameters:
    ///   - existing: the actions of the scene that write the entity's characteristic, with their target values.
    ///   - target: the target value of the new action.
    static func decide(existing: [(id: ActionID, target: NSNumber)], target: NSNumber) -> SceneActionDecision {
        if existing.contains(where: { $0.target == target }) {
            return .keep
        }
        if let outdated = existing.first {
            return .replace(outdated.id)
        }
        return .add
    }
}
