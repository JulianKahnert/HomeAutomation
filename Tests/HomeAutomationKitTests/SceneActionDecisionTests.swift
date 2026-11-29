//
//  SceneActionDecisionTests.swift
//  HomeAutomationKit
//

@testable import Adapter
import Foundation
import Testing

struct SceneActionDecisionTests {
    private typealias Decision = SceneActionDecision<String>

    @Test func keepsAnActionWithTheSameTarget() {
        let decision = Decision.decide(existing: [(id: "a", target: NSNumber(value: 1))], target: NSNumber(value: 1))
        #expect(decision == .keep)
    }

    @Test func replacesAnActionWithAnotherTarget() {
        let decision = Decision.decide(existing: [(id: "a", target: NSNumber(value: 0))], target: NSNumber(value: 1))
        #expect(decision == .replace("a"))
    }

    @Test func addsWhenNoActionExists() {
        #expect(Decision.decide(existing: [], target: NSNumber(value: 1)) == .add)
    }
}
