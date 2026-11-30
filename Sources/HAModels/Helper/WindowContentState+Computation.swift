//
//  WindowContentState+Computation.swift
//  HAModels
//

import Foundation
import Logging

public extension WindowContentState {
    /// When the window opened: the oldest of the newest changes that carry this `end`. A window that is closed and
    /// reopened into a deadline that ran before counts from the reopening; an overdue one keeps its start.
    /// - Parameter history: The deadline entity's changes, newest first.
    /// - Returns: `nil` when the history does not show it.
    static func opened(end: Date, history: [EntityStorageItem]) -> Date? {
        var opened: Date?
        for item in history {
            guard item.deadline?.end == end else { break }
            opened = item.timestamp
        }
        return opened
    }

    /// The room and window name of the deadline of a window contact standing at `place`; `nil` for a deadline that hangs on
    /// no function (a deadline of the server's own: the fireplace question) or on one without a room.
    static func window(at place: Place) -> (room: String, name: String)? {
        guard let room = place.room, let name = place.device?.name ?? place.function?.name else { return nil }
        return (room.name, name)
    }

    /// Whether a deadline is the deadline of a window: a property of type `.deadline` owned by a function.
    static func isWindowDeadline(_ key: PropertyKey) -> Bool {
        key.type == .deadline && key.function != nil
    }

    /// The content state of the open windows: every deadline that is running or overdue is one offenes Fenster.
    /// Überschritten first, then by Fensterschließzeit, window name as tiebreak.
    /// - Parameter windows: The deadline of each window with the moment it opened.
    init(windows: [(place: Place, deadline: Deadline, opened: Date)], outdoorTemperature: Double?) {
        let contentWindows: [Window] = windows.compactMap { window in
            guard let end = window.deadline.end, let names = Self.window(at: window.place) else { return nil }
            return Window(id: Window.id(room: names.room, name: names.name),
                          name: names.name,
                          room: names.room,
                          opened: window.opened,
                          closeBy: end,
                          isOverdue: window.deadline.isOverdue)
        }
        let sorted = contentWindows.sorted { lhs, rhs in
            if lhs.isOverdue != rhs.isOverdue { return lhs.isOverdue }
            if lhs.closeBy != rhs.closeBy { return lhs.closeBy < rhs.closeBy }
            return lhs.name < rhs.name
        }
        self.init(sortedWindows: sorted, outdoorTemperature: outdoorTemperature)
    }
}

public extension WindowContentState {
    /// The content state from the stored deadline states: the one computation behind the Live Activity (memory of the
    /// `HomeManager`) and `GET /windowstates` (the database).
    /// - Parameters:
    ///   - deadlines: The current state of every deadline property.
    ///   - history: The changes of one deadline property, newest first.
    ///   - place: Where the function of a window contact stands now; `nil` for one the directory does not know.
    ///   - outdoorTemperature: The outdoor temperature of a home; the activity shows the one of the home whose window closes first.
    init(deadlines: [EntityStorageItem],
         history: @Sendable (PropertyKey) async -> [EntityStorageItem],
         place: @Sendable (PropertyKey) async -> Place?,
         outdoorTemperature: @Sendable (HomeName) async -> Double?) async {
        var windows: [(place: Place, deadline: Deadline, opened: Date)] = []
        for item in deadlines where Self.isWindowDeadline(item.key) {
            guard let deadline = item.deadline, let end = deadline.end, let place = await place(item.key) else { continue }
            let changes = await history(item.key)
            windows.append((place, deadline, WindowContentState.opened(end: end, history: changes) ?? item.timestamp))
        }
        let first = windows.min { ($0.deadline.end ?? .distantFuture) < ($1.deadline.end ?? .distantFuture) }
        let outdoor: Double?
        if let home = first?.place.home { outdoor = await outdoorTemperature(home) } else { outdoor = nil }
        self.init(windows: windows, outdoorTemperature: outdoor)
    }
}

public extension HomeManagable {
    /// The window Live Activity's content state, computed from the window deadlines and the outdoor temperature.
    func getWindowContentState() async -> WindowContentState {
        let deadlines = await states(of: .deadline)
        return await WindowContentState(deadlines: deadlines,
                                        history: { await getFullEntityHistory(with: $0, limit: 50) },
                                        place: { await place(of: $0) },
                                        outdoorTemperature: { home in
                                            guard let key = await outdoorTemperatureKey(of: home) else { return nil }
                                            return await currentEntity(with: key)?.temperatureInC?.value
                                        })
    }
}

private extension StorageRepository {
    static var log: Logger { Logger(label: "StorageRepository") }
}

public extension StorageRepository {
    /// The stored state of `key`; `nil` while there is none. A failure of the storage is logged, not swallowed.
    func currentOrNil(_ key: PropertyKey) async -> EntityStorageItem? {
        do {
            return try await getCurrent(key)
        } catch {
            Self.log.warning("Failed to read the stored state of a property", metadata: ["key": "\(key)", "error": "\(error)"])
            return nil
        }
    }

    /// The latest changes of `key`; empty on a failure of the storage, which is logged.
    func historyOrEmpty(for key: PropertyKey) async -> [EntityStorageItem] {
        do {
            return try await getHistory(for: key, startDate: nil, endDate: nil, cursor: nil, limit: 50)
        } catch {
            Self.log.warning("Failed to read the history of a property", metadata: ["key": "\(key)", "error": "\(error)"])
            return []
        }
    }

    /// The content state of the open windows from the stored states, for the API (no running core needed). The places come
    /// from the directory the caller passes.
    func windowContentState(directory: any FunctionDirectory) async throws -> WindowContentState {
        let deadlines = try await getAllCurrent(of: .deadline)
        let levels = await directory.levels()
        return await WindowContentState(deadlines: deadlines,
                                        history: { await self.historyOrEmpty(for: $0) },
                                        place: { await directory.place(of: $0) },
                                        outdoorTemperature: { home in
                                            guard let id = levels.homeID(named: home) else { return nil }
                                            return await self.currentOrNil(PropertyKey(home: id, type: .temperatureSensor))?.temperatureInC?.value
                                        })
    }
}
