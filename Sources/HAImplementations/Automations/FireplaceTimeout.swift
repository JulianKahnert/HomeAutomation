//
//  FireplaceTimeout.swift
//  HAImplementations
//

import Foundation
import HAModels

/// Asks "Ist der Kamin noch an?" `Fireplace.maxDuration` after the fireplace was switched on, and ends it when
/// nobody answers (glossary: fireplace question, fireplace end).
///
/// One automation per fireplace room (the configuration names the room); a house may have any number of fireplaces.
///
/// - At the question it reports the `fireplaceQuestion` of the room overdue and starts the question Live Activity on every device.
/// - "Ja" (`POST /heating/fireplace/answer`) sets the next question `Fireplace.maxDuration` ahead; "Nein" switches
///   the fireplace off. Either change ends the Live Activity on every device, also on the devices nobody answered on.
/// - Without an answer it switches the fireplace off `Fireplace.answerTimeout` after asking, with the push
///   "Kamin aus", like the former fixed end.
///
/// All times count from what the server stored, so a server restart neither restarts nor skips them. Ending the
/// fireplace reports the entity off (origin `server`), which tells the rooms that follow it to return to their plan.
public struct FireplaceTimeout: Automatable {
    public var isActive = true
    public let name: String
    /// The room with the fireplace this automation watches.
    public let room: FireplaceRoom
    /// Every change runs to its end in order: a superseded run could cut the Live Activity send of the question
    /// by the change event that very question causes.
    public var lanePolicy: LanePolicy { .runEach }

    public init(_ name: String? = nil, room: FireplaceRoom) {
        self.name = name ?? "fireplace-timeout-\(room.home.name)-\(room.room.name)"
        self.room = room
    }

    /// The state and the question property of the fireplace room; `nil` while the directory does not know the room.
    private func keys(using homeManager: HomeManagable) async -> (id: RoomID, state: PropertyKey, question: PropertyKey)? {
        guard let id = await homeManager.roomID(home: room.home, room: room.room) else { return nil }
        return (id, PropertyKey(room: id, type: .fireplaceState), PropertyKey(room: id, type: .fireplaceQuestion))
    }

    public func shouldTrigger(with event: HomeEvent, using homeManager: HomeManagable) async throws -> Bool {
        switch event {
        case .time(let date):
            guard let keys = await keys(using: homeManager) else { return false }
            let state = Fireplace.state(of: await homeManager.currentEntity(with: keys.state), question: await homeManager.currentEntity(with: keys.question))
            guard state.isOn else { return false }
            let due = state.isAsking ? state.endsAt : state.asksAt
            return due.map { date >= $0 } ?? false
        case .change(let reading):
            // An answer, the fireplace switched off, or the question just asked: execute decides what is left to do.
            return room.stateQuery.matches(reading) || room.questionQuery.matches(reading)
        case .sunrise, .sunset, .serverStarted, .configDeployed:
            return false
        }
    }

    public func execute(using homeManager: HomeManagable) async throws {
        try await execute(using: homeManager, on: AutomationRunContext.event, now: Date())
    }

    func execute(using homeManager: HomeManagable, on event: HomeEvent?, now: Date) async throws {
        guard let keys = await keys(using: homeManager) else { return }
        let fireplace = try await current(keys.state, using: homeManager)
        let question = try await current(keys.question, using: homeManager)
        let state = Fireplace.state(of: fireplace, question: question)

        guard state.isOn else {
            // "Nein", the switch in the app or the end without answer: an open question closes for everyone.
            guard question?.deadline?.isOverdue == true else { return }
            _ = try await homeManager.report(keys.question, value: .text(Deadline.none.text), origin: .server, ifCurrent: { $0?.deadline?.isOverdue == true })
            await endQuestion(using: homeManager)
            return
        }

        if state.isAsking {
            guard let endsAt = state.endsAt, now >= endsAt else { return }
            try await end(since: state.since, key: keys.state, using: homeManager)
            return
        }

        // "Ja": the next question is set ahead, the open one closes for everyone.
        if case .change(let reading)? = event, room.questionQuery.matches(reading), case .running? = reading.deadline {
            await endQuestion(using: homeManager)
        }

        guard let asksAt = state.asksAt, let since = state.since, now >= asksAt else { return }
        try await ask(at: asksAt, since: since, read: question, keys: keys, using: homeManager)
    }

    /// Opens the question unless another writer (an answer "Ja") changed it since this run read it.
    private func ask(at asksAt: Date, since: Date, read question: EntityStorageItem?, keys: (id: RoomID, state: PropertyKey, question: PropertyKey), using homeManager: HomeManagable) async throws {
        let asked = Deadline.overdue(since: asksAt)
        guard try await homeManager.report(keys.question, value: .text(asked.text), origin: .server, ifCurrent: { item in
            item?.value == question?.value
        }) else { return }
        // The question was reported after the switch-on, so the state now reads it as open.
        let endsAt = asksAt.addingTimeInterval(Fireplace.answerTimeout)
        log.info("Asking whether the fireplace still burns", metadata: ["endsAt": "\(endsAt)"])
        let contentState = FireplaceContentState(roomId: keys.id.raw.uuidString, since: since, endsAt: endsAt)
        let options = LiveActivityOptions(alert: .init(title: "Ist der Kamin noch an?", body: "Ohne Antwort schaltet der Server den Kamin-Modus aus."),
                                          staleDate: endsAt,
                                          priority: .high)
        await homeManager.deliver(.liveActivity(contentState: contentState, activityName: FireplaceContentState.activityTypeName, options: options))
    }

    /// Nobody answered: switches the fireplace off, decided where the state is set so an answer or a new start
    /// that came in since the trigger is not overruled.
    private func end(since: Date?, key: PropertyKey, using homeManager: HomeManagable) async throws {
        guard try await homeManager.report(key, value: .bool(false), origin: .server, ifCurrent: { item in
            item?.isFireplaceOn == true && item?.timestamp == since
        }) else { return }
        // The change of the switch closes the question and ends the Live Activity in the next run.
        await homeManager.deliver(.push(title: "Kamin aus",
                               message: "Niemand hat bestätigt, dass der Kamin noch an ist. Die Heizkörper folgen wieder dem Plan.",
                               id: Fireplace.notificationId(for: room)))
    }

    /// The stored item, `nil` for an entity the server never held; any other read failure ends the run.
    private func current(_ key: PropertyKey, using homeManager: HomeManagable) async throws -> EntityStorageItem? {
        do {
            return try await homeManager.getCurrentEntity(with: key)
        } catch OptionalError.notFound {
            return nil
        }
    }

    private func endQuestion(using homeManager: HomeManagable) async {
        log.info("Ending the fireplace question on every device")
        await homeManager.deliver(.endLiveActivities(activityType: FireplaceContentState.activityTypeName, finalContentState: FireplaceContentState.ended))
    }
}
