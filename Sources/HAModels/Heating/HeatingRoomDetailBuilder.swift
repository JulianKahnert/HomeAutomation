//
//  HeatingRoomDetailBuilder.swift
//  HAModels
//

import Foundation

/// What the aggregation needs to know about a room: its radiators' entities, the optional room sensor
/// and the plan. Built from the room's heating automation.
public struct HeatingRoomSources: Sendable, Equatable {
    public struct Radiator: Sendable, Equatable {
        public let name: String
        public let temperatureKey: PropertyKey
        public let valvePositionKey: PropertyKey
        /// The radiator's target temperature; needed to see manual changes ("observed").
        public let targetTemperatureKey: PropertyKey?
        /// The functions the commands to this radiator went to: what picks its writes out of the journal.
        public let functions: Set<FunctionID>

        public init(name: String, temperatureKey: PropertyKey, valvePositionKey: PropertyKey, targetTemperatureKey: PropertyKey? = nil, functions: Set<FunctionID> = []) {
            self.name = name
            self.temperatureKey = temperatureKey
            self.valvePositionKey = valvePositionKey
            self.targetTemperatureKey = targetTemperatureKey
            self.functions = functions
        }
    }

    /// A room sensor of the room.
    public struct RoomSensor: Sendable, Equatable {
        /// The name of the device, shown as the source of the actual value.
        public let name: String
        public let key: PropertyKey

        public init(name: String, key: PropertyKey) {
            self.name = name
            self.key = key
        }
    }

    /// A contact of the room whose history gives window and fireplace events a duration.
    public struct Contact: Sendable, Equatable {
        /// `.window` or `.fireplace`.
        public let source: HeatingEventSource
        public let name: String
        public let key: PropertyKey

        public init(source: HeatingEventSource, name: String, key: PropertyKey) {
            self.source = source
            self.name = name
            self.key = key
        }
    }

    public let roomID: RoomID
    public let name: String
    /// The label under the room's bar in the overview; `nil` derives it from `name`.
    public var shortName: String?
    public let radiators: [Radiator]
    /// The time zone of the home the room stands in: the days and the plan switch points follow its clock.
    public var timeZone: TimeZone
    /// The room sensors; the actual value is the mean of the room sensors and the thermostats together.
    public var roomSensors: [RoomSensor]
    /// The plan target of the room, a value of the room: `RoomHeating` reports it at every switch point, its history is
    /// the plan line.
    public var planTargetKey: PropertyKey { PropertyKey(room: roomID, type: .targetTemperature) }
    /// The functions the commands to the room's radiators went to: what picks the room's writes out of the journal.
    public var journalFunctions: Set<FunctionID> { radiators.reduce(into: Set<FunctionID>()) { $0.formUnion($1.functions) } }
    /// The calendar of the room's home.
    public var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }
    /// The time zone of rooms whose home names none (the house this server was built for).
    public static let defaultTimeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt

    /// Fallback for plan targets before the first plan target was reported.
    public var plan: HeatingPlan?
    /// Whether the room lists the fireplace as a contact (glossary: fireplace mode).
    public var followsFireplace: Bool
    public var contacts: [Contact]

    public init(roomID: RoomID,
                name: String,
                radiators: [Radiator],
                roomSensors: [RoomSensor] = [],
                timeZone: TimeZone = HeatingRoomSources.defaultTimeZone,
                plan: HeatingPlan?,
                followsFireplace: Bool = false,
                contacts: [Contact] = []) {
        self.contacts = contacts
        self.followsFireplace = followsFireplace
        self.roomID = roomID
        self.name = name
        self.radiators = radiators
        self.roomSensors = roomSensors
        self.timeZone = timeZone
        self.plan = plan
    }
}

/// Builds the time grid of a room for the room endpoint: actual value, plan target and valves, each
/// resampled as "last value at or before the grid point".
///
/// It reads through two narrow protocols and asks for everything a screen needs at once: one history batch for all keys of
/// all rooms of the screen and, for the events, one command read. The app runs it over `POST /history/query` and
/// `GET /journal/commands`; the tests run it over memory.
public struct HeatingRoomDetailBuilder: Sendable {
    private let history: any HeatingHistoryReading
    private let commands: any HeatingCommandReading
    private let now: @Sendable () -> Date
    private let sensorFailureLimit: TimeInterval

    /// - Parameters:
    ///   - sensorFailureLimit: A reading older than this no longer counts: the grid shows a gap.
    ///     Rows are only stored when a value changed, so the limit counts from the later of the last change and the
    ///     last report: an unchanged value that still reports shows no gap, a silent sensor does.
    public init(history: any HeatingHistoryReading,
                commands: any HeatingCommandReading,
                now: @escaping @Sendable () -> Date = { Date() },
                sensorFailureLimit: TimeInterval = 6 * 3_600) {
        self.history = history
        self.commands = commands
        self.now = now
        self.sensorFailureLimit = sensorFailureLimit
    }

    /// The builder over a storage and a journal: what the tests and a database-backed reader use.
    /// - Parameter lastReport: When an entity last reported (stored per entity, written at most every five minutes); the storage's current state by default.
    public init(storage: any StorageRepository,
                journal: any JournalStore,
                now: @escaping @Sendable () -> Date = { Date() },
                sensorFailureLimit: TimeInterval = 6 * 3_600,
                lastReport: (@Sendable (PropertyKey) async -> Date?)? = nil) {
        self.init(history: StorageHistoryReader(storage: storage, lastReport: lastReport),
                  commands: JournalCommandReader(journal: journal),
                  now: now,
                  sensorFailureLimit: sensorFailureLimit)
    }

    /// The keys the detail of `room` reads.
    static func keys(of room: HeatingRoomSources, includeEvents: Bool) -> [PropertyKey] {
        var keys = room.radiators.flatMap { [$0.temperatureKey, $0.valvePositionKey] } + room.roomSensors.map(\.key) + [room.planTargetKey]
        if includeEvents {
            keys += room.contacts.map(\.key) + room.radiators.compactMap(\.targetTemperatureKey)
        }
        return keys
    }

    /// - Parameter includeEvents: `false` leaves `events` empty and skips the contact and target histories they
    ///   need; the overview only reads the samples.
    public func detail(for room: HeatingRoomSources, range: HeatingRange, includeEvents: Bool = true) async throws -> HeatingRoomDetail {
        try await details(for: [room], range: range, includeEvents: includeEvents)[0]
    }

    /// The details of several rooms over one history batch; the result keeps the order of `rooms`.
    public func details(for rooms: [HeatingRoomSources], range: HeatingRange, includeEvents: Bool = true) async throws -> [HeatingRoomDetail] {
        let end = now()
        let start = end.addingTimeInterval(-range.duration)
        let keys = Array(Set(rooms.flatMap { Self.keys(of: $0, includeEvents: includeEvents) }))
        let data = try await history.history(of: keys, start: start, end: end.addingTimeInterval(1), includeOrigin: includeEvents)
        var details: [HeatingRoomDetail] = []
        for room in rooms {
            let writes = includeEvents
                ? try await commands.heatingWrites(functions: room.journalFunctions, start: start, end: end)
                : []
            details.append(build(room, range: range, start: start, end: end, data: data, writes: writes, includeEvents: includeEvents))
        }
        return details
    }

    private func build(_ room: HeatingRoomSources,
                       range: HeatingRange,
                       start: Date,
                       end: Date,
                       data: [PropertyKey: HeatingHistorySeries],
                       writes allWrites: [ActionLogItem],
                       includeEvents: Bool) -> HeatingRoomDetail {
        let calendar = room.calendar
        let grid = stride(from: start, through: end, by: range.step).map { $0 }

        func series(_ key: PropertyKey, value: (EntityStorageItem) -> Double?) -> Series {
            let found = data[key] ?? HeatingHistorySeries()
            return Series(points: found.all.sorted { $0.timestamp < $1.timestamp }.compactMap { item in value(item).map { (item.timestamp, $0) } }, lastReport: found.lastReport)
        }
        func items(_ key: PropertyKey) -> [EntityStorageItem] {
            (data[key]?.all ?? []).sorted { $0.timestamp < $1.timestamp }
        }

        let thermostatTemps = room.radiators.map { radiator in series(radiator.temperatureKey) { $0.temperatureInC?.value } }
        let valves = room.radiators.map { radiator in series(radiator.valvePositionKey) { $0.valvePositionPercent.map(Double.init) } }
        let sensorTemps = room.roomSensors.map { sensor in series(sensor.key) { $0.temperatureInC?.value } }
        let planItems = items(room.planTargetKey).compactMap { item in item.targetTemperatureInC.map { (item.timestamp, $0) } }
        var contactItems: [PropertyKey: [EntityStorageItem]] = [:]
        var targetItems: [String: [EntityStorageItem]] = [:]
        if includeEvents {
            for contact in room.contacts { contactItems[contact.key] = items(contact.key) }
            for radiator in room.radiators {
                if let id = radiator.targetTemperatureKey { targetItems[radiator.name] = items(id) }
            }
        }

        let samples = grid.map { date -> HeatingSample in
            let sensorValues = sensorTemps.map { $0.value(at: date, limit: sensorFailureLimit) }
            let thermostatValues = thermostatTemps.map { $0.value(at: date, limit: sensorFailureLimit) }
            // Every living thermometer counts once, room sensors and thermostats alike.
            let ist = Self.mean((sensorValues + thermostatValues).compactMap { $0 })
            let planned = planItems.planTarget(at: date) ?? room.plan?.planTarget(at: date, calendar: calendar)
            let valveValues = room.radiators.indices.map { index -> Double? in
                // A radiator whose own temperature went silent shows no valve either.
                if !thermostatTemps[index].isEmpty, thermostatTemps[index].value(at: date, limit: sensorFailureLimit) == nil { return nil }
                return valves[index].value(at: date, limit: nil)
            }
            return HeatingSample(date: date, ist: ist, sollPlan: planned, valves: valveValues, temperatures: sensorValues + thermostatValues)
        }

        // Only what reached a radiator is an event: the journal rows are the executed commands.
        let events = includeEvents
            ? HeatingEventBuilder(room: room,
                                  writes: allWrites,
                                  planItems: planItems,
                                  contactItems: contactItems,
                                  targetItems: targetItems,
                                  start: start,
                                  end: end).events()
            : []

        let istSeries = sensorTemps + thermostatTemps
        let thermometers = room.roomSensors.map { HeatingThermometer(name: $0.name, kind: .roomSensor) }
            + room.radiators.map { HeatingThermometer(name: $0.name, kind: .thermostat) }
        return HeatingRoomDetail(roomID: room.roomID,
                                 name: room.name,
                                 range: range,
                                 istSource: Self.istSource(for: room),
                                 radiators: room.radiators.map(\.name),
                                 thermometers: thermometers,
                                 samples: samples,
                                 lastIst: istSeries.compactMap { $0.points.last?.date }.max(),
                                 events: events)
    }

    private static func istSource(for room: HeatingRoomSources) -> HeatingIstSource {
        let sensors = room.roomSensors.map(\.name)
        let thermostats = room.radiators.map(\.name)
        if sensors.isEmpty { return .thermostats(thermostats) }
        return thermostats.isEmpty ? .roomSensors(sensors) : .thermometers(sensors + thermostats)
    }

    private static func mean(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }
}

private struct Series {
    let points: [(date: Date, value: Double)]
    /// When the entity last reported; keeps the last point alive while the value is unchanged.
    var lastReport: Date?

    var isEmpty: Bool { points.isEmpty }

    /// The last value at or before `date`; `nil` when there is none or it is older than `limit`.
    func value(at date: Date, limit: TimeInterval?) -> Double? {
        var low = 0, high = points.count
        while low < high {
            let mid = (low + high) / 2
            if points[mid].date <= date { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return nil }
        let point = points[low - 1]
        if let limit {
            let isLast = low == points.count
            let alive = isLast ? max(point.date, lastReport ?? point.date) : point.date
            if date.timeIntervalSince(alive) > limit { return nil }
        }
        return point.value
    }
}

extension [(Date, Double)] {
    /// The last stored plan target at `date`; `margin` lets a state that was stored a moment later still count.
    func planTarget(at date: Date, margin: TimeInterval = 0) -> Double? {
        last { $0.0 <= date.addingTimeInterval(margin) }?.1
    }
}
