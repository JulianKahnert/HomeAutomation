//
//  EntityInfoDisplayTests.swift
//  ControllerTests
//

@testable import Controller
import HAModels
import Testing

@Suite("EntityInfo display")
struct EntityInfoDisplayTests {
    @Test("the display name is the title the server sent, with the room in it")
    func displayNameIsTheTitle() {
        let motion = EntityInfo(key: PropertyKey(function: FunctionID(), type: .motionSensor), title: "Eve Motion (Arbeitszimmer)")

        #expect(motion.displayName == "Eve Motion (Arbeitszimmer)")
    }

    @Test("the id follows the key, not the title")
    func idFollowsTheKey() {
        let key = PropertyKey(function: FunctionID(), type: .motionSensor)

        #expect(EntityInfo(key: key, title: "A").id == EntityInfo(key: key, title: "B").id)
        #expect(EntityInfo(key: key, title: "A").id != EntityInfo(key: PropertyKey(function: FunctionID(), type: .motionSensor), title: "A").id)
    }
}
