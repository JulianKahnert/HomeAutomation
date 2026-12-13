//
//  WindowOpen.swift
//
//
//  Created by Julian Kahnert on 01.07.24.
//

import Foundation
import HAModels
import Shared

public struct WindowOpen: Automatable {
    public var isActive = true
    public let name: String
    public let windowContact: ContactSensorDevice
    public let notificationWait: Duration

    /// How long a change of the contact must stand before the window reacts. A contact that flaps (open and closed
    /// within a second) or a window moved from tilted to fully open (closed for a moment) would otherwise start and end
    /// the window Live Activity and restart the Lüftungslimit. A constant, not a stored property: the config repository
    /// posts this automation as JSON and must keep decoding.
    static let debounce: Duration = .seconds(5)

    public init(_ name: String, windowContact: ContactSensorDevice, notificationWait: Duration = .minutes(15)) {
        self.name = name
        self.windowContact = windowContact
        self.notificationWait = notificationWait
    }

    public func shouldTrigger(with event: HomeEvent, using homeManager: HomeManagable) async throws -> Bool {
        switch event {
        case .change(let reading):
            return windowContact.contactSensorQuery.matches(reading)
        case .serverStarted:
            // Set the window up again from the current state, without waiting for the adapter to re-send it.
            do {
                return try await windowContact.isContactOpen(with: homeManager)
            } catch {
                log.warning("Contact unreadable on server start, window not set up again",
                            metadata: ["query": "\(windowContact.contactSensorQuery)", "error": "\(error)"])
                return false
            }
        case .time, .sunrise, .sunset, .configDeployed:
            return false
        }
    }

    public func execute(using homeManager: HomeManagable) async throws {
        try await execute(using: homeManager, on: AutomationRunContext.event, now: Date(), sleep: { try await Task.sleep(for: $0) })
    }

    /// Reports the open window's deadline and its überschritten state at the Fensterschließzeit, then repeats the
    /// alert once per Lüftungslimit while the window stays open.
    ///
    /// - A report (`event`) waits `debounce` first and then reads the contact, so the lane's next event of this window
    ///   (the lane supersedes) cancels a run whose change did not stand: a window that opens and closes within the
    ///   debounce reports nothing, and one that closes and opens again keeps its stored deadline, because the close
    ///   run is cancelled before it reports `none`. A server start does not wait.
    /// - On a report (`event`) the window opened `now`, the time of the event (captured before the debounce). On a server start it has been open since the timestamp
    ///   of its contact's current state, so the Live Activity keeps its real opening time and the run waits
    ///   only for the rest of the Lüftungslimit.
    func execute(using homeManager: HomeManagable, on event: HomeEvent?, now: Date, sleep: @Sendable (Duration) async throws -> Void) async throws {
        log.debug("Executing 'WindowOpen' automation")
        // `now` stays the time of the event: the Lüftungslimit counts from the real opening, not from the end of the debounce.
        var current = now
        if case .change = event {
            try await sleep(Self.debounce)
            current = now.addingTimeInterval(Self.debounce.timeInterval)
        }
        let isWindowOpen = try await windowContact.isContactOpen(with: homeManager)

        // Clear window state when window closes early
        guard isWindowOpen else {
            log.debug("Skipping 'WindowOpen' automation, window is closed")
            try await reportDeadline(.none, using: homeManager)
            return
        }

        // A window whose deadline is already stored keeps it: a replay of "open" (the adapter's resync after
        // a server start) must not restart its Lüftungslimit.
        let closeBy: Date
        if let stored = await storedDeadline(using: homeManager)?.end {
            closeBy = stored
        } else {
            let openSince = await homeManager.getCurrentEntities(matching: windowContact.contactSensorQuery).filter { $0.isContactOpen == true }.map(\.timestamp).min()
            let opened = event == .serverStarted ? (openSince ?? now) : now
            closeBy = opened.addingTimeInterval(notificationWait.timeInterval)
        }

        try await reportDeadline(.running(until: closeBy), using: homeManager)

        let remaining = closeBy.timeIntervalSince(current)
        if remaining > 0 {
            log.debug("Start sleeping until the Fensterschließzeit", metadata: ["remaining": "\(remaining)"])
            try await sleep(.seconds(remaining))
        }

        // The window projection shows the window überschritten and alerts the resident.
        log.debug("Fensterschließzeit reached, reporting the window überschritten")
        try await reportDeadline(.overdue(since: closeBy), using: homeManager)

        // After the wait it is the Fensterschließzeit, unless it had passed before the run began.
        try await remindWhileOpen(closeBy: closeBy, now: max(current, closeBy), using: homeManager, sleep: sleep)
    }

    /// Repeats the alert "Fenster schließen" once per Lüftungslimit after the Fensterschließzeit, as long as the window
    /// stays open: with a Lüftungslimit of 10 minutes the resident is alerted at 10, 20, 30 … minutes.
    ///
    /// The run that reports the window closed supersedes this one and so ends the reminders. The reminders keep the
    /// rhythm of the Fensterschließzeit, also when a server start or a replay of "open" starts the run again, so no
    /// restart sends an extra alert.
    private func remindWhileOpen(closeBy: Date, now: Date, using homeManager: HomeManagable, sleep: @Sendable (Duration) async throws -> Void) async throws {
        let interval = notificationWait.timeInterval
        // A Lüftungslimit of zero has no rhythm to repeat in.
        guard interval > 0 else { return }

        // The first reminder still to come: the alert at the Fensterschließzeit itself went with the überschritten report.
        let elapsed = max(0, now.timeIntervalSince(closeBy))
        var reminder = closeBy.addingTimeInterval(interval * ((elapsed / interval).rounded(.down) + 1))
        var wait = reminder.timeIntervalSince(now)
        while true {
            log.debug("Waiting for the next reminder", metadata: ["remaining": "\(wait)"])
            try await sleep(.seconds(wait))

            guard try await windowContact.isContactOpen(with: homeManager) else {
                log.debug("Window closed, no further reminder")
                return
            }
            log.debug("Window still open, repeating the alert", metadata: ["reminder": "\(reminder)"])
            guard let key = await deadlineKey(using: homeManager), try await WindowProjection.remind(of: key, using: homeManager) else { return }

            reminder = reminder.addingTimeInterval(interval)
            wait = interval
        }
    }

    /// The property that holds this window's deadline, one per window: a `.deadline` of the function of the contact (the
    /// first that fits the query, in the order of the directory). `nil` while the directory has no such contact.
    func deadlineKey(using homeManager: HomeManagable) async -> PropertyKey? {
        guard let function = await homeManager.resolve(windowContact.contactSensorQuery).first?.function else { return nil }
        return PropertyKey(function: function, type: .deadline)
    }

    /// Reports the deadline of this window unless it already holds it. An overdue deadline is never taken back
    /// to running for the same end, so a replay after a restart changes nothing and sends nothing.
    private func reportDeadline(_ deadline: Deadline, using homeManager: HomeManagable) async throws {
        // The stored deadline went through its text form, which can move the end by a fraction of a microsecond;
        // compare in that form so the same end counts as the same deadline.
        let deadline = Deadline(text: deadline.text) ?? deadline
        // Decided where the state is set, so a report of another writer in between cannot be overwritten blindly.
        // (`report` itself leaves a value-identical replay alone.)
        guard let key = await deadlineKey(using: homeManager) else {
            log.warning("The window contact is not in the directory, its deadline is not reported", metadata: ["query": "\(windowContact.contactSensorQuery)"])
            return
        }
        try await homeManager.report(key, value: .text(deadline.text), origin: .server, ifCurrent: { item in
            if case .running(let until) = deadline { return item?.deadline != .overdue(since: until) }
            return true
        })
    }

    /// The deadline this window holds, `nil` when none is stored or it is `none`.
    private func storedDeadline(using homeManager: HomeManagable) async -> Deadline? {
        guard let key = await deadlineKey(using: homeManager) else { return nil }
        let deadline = await homeManager.currentEntity(with: key)?.deadline
        return deadline?.end == nil ? nil : deadline
    }
}
