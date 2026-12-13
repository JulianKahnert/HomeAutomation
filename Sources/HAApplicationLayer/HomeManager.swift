//
//  HomeManager.swift
//  HomeAutomation
//
//  Created by Julian Kahnert on 01.07.24.
//

import Foundation
import HAModels
import Logging
import Shared

@HomeManagerActor
public final class HomeManager: HomeManagable {
    /// Number of times a command is sent to the adapter before it is dropped.
    nonisolated private static let maxAttempts = 3

    private let log: Logger
    private let commandCache: CommandCache
    private let journal: Journal

    private let getAdapter: () async -> (any EntityAdapterable)?
    private let location: any LocationProviding
    private let directory: any FunctionDirectory
    private let storageRepo: StorageRepository
    private let deliveries: DeliveryQueue
    private let storageUpkeep: (any StorageUpkeep)?
    /// Hands a changed, already checked server-owned state to the event stream (`report`).
    private let onReportedChange: @Sendable (Reading) -> Void
    /// The last command that reached each radiator, keyed by room and radiator name; loaded from the journal at
    /// start and kept current by `perform`, so a decision never reads the database.
    private var lastWrites: [FunctionID: ActionLogItem] = [:]
    /// The changes of every entity of the last `readingRetention`, newest first; what a decision compares
    /// (the rise `FireplaceReminder` looks for). Fills from the changes since the start.
    private var recentReadings: [PropertyKey: [EntityStorageItem]] = [:]
    nonisolated private static let readingRetention: TimeInterval = 3 * 3600
    nonisolated private static let readingLimit = 500
    /// The current state of every entity, loaded from the database at start and then the last change, never a
    /// replay. No expiry and no eviction, so a replay is no change however long ago the last change was.
    private var currentStates: [PropertyKey: EntityStorageItem] = [:]
    /// When each source (the origin of a report) last reported, a replay included. Memory only: empty after a
    /// restart until the first report, so a silent source differs from an unchanged one.
    private var lastReportBySource: [Origin: Date] = [:]
    /// One retry slot per entity: a newer failed action replaces an older queued one, so the newest
    /// intent wins. `PropertyKey` carries the characteristic, so a lamp's brightness and color
    /// temperature occupy separate slots; `turnOn` and `turnOff` share the switcher slot on purpose —
    /// replaying both would be contradictory.
    private var failedActions: [PropertyKey: (action: HomeManagableAction, attempt: Int, runId: UUID?, heating: HeatingWriteReason?, intent: UInt64)] = [:]
    /// The number of the newest intent per entity. A command that finishes after a newer one for its entity
    /// started is stale: it neither queues a retry nor becomes the last heating write.
    private var newestIntent: [PropertyKey: UInt64] = [:]
    /// Changed entity states on their way to the database. One task drains it in order, so a burst
    /// of events (the adapter's full resync on every reconnect) uses one database connection at a
    /// time instead of one query per event at once.
    private let persistQueue: AsyncStream<PersistJob>.Continuation
    /// What the persist task does next: save a change, or note a report that changed nothing.
    private enum PersistJob: Sendable {
        case change(EntityStorageItem)
        case lastReport(PropertyKey, Date)

        var key: PropertyKey {
            switch self {
            case .change(let item): return item.key
            case .lastReport(let key, _): return key
            }
        }
    }

    /// A report that changed nothing writes its time to the database at most this often per entity (the time of a
    /// change is stored with the change itself).
    public static let lastReportWriteInterval: TimeInterval = 5 * 60
    /// When the time of each entity's last report was last handed to the database (or loaded from it).
    private var lastReportQueued: [PropertyKey: Date] = [:]
    private let now: @Sendable () -> Date
    /// Far above one full resync (~200 entities); only reached while the database is stuck. The
    /// oldest queued states are dropped first. An entity whose only queued state is dropped is
    /// missing from the history until its next change, because a replay of that value is not queued.
    nonisolated private static let persistQueueLimit = 5_000
    /// States dropped since the queue last had room again; keeps a stuck database from flooding the log.
    private var droppedPersistItems = 0
    private var liveness = HomeKitLiveness(startedAt: Date())
    /// Names why the server is degraded for a reason outside HomeKit (a scheduled job that keeps failing), `nil` when there is none.
    private var serverDegradedReason: (@Sendable () async -> String?)?
    private var alertReason: (@Sendable () async -> String?)?

    /// - Parameters:
    ///   - retryTicks: Cadence at which queued failed actions are retried. Pass a stream to drive the
    ///     retries deterministically; the default is a 5s timer.
    ///   - storageUpkeep: What the database upkeep steps do; `nil` does nothing.
    ///   - onReportedChange: Called with each changed state set by `report`, with the place it stands at; the server yields
    ///     `HomeEvent.change`.
    ///   - persistRetryDelays: Pauses between the attempts to save one entity state; one more attempt
    ///     than there are delays.
    ///   - logger: Where the manager logs; a test passes one with its own handler to read the log lines.
    public init(getAdapter: @escaping () async -> (any EntityAdapterable)?,
                storageRepo: StorageRepository,
                notificationSender: NotificationSender,
                location: any LocationProviding,
                directory: any FunctionDirectory = EmptyFunctionDirectory(),
                journal: Journal = Journal(store: InMemoryJournalStore()),
                commandCache: CommandCache = CommandCache(),
                storageUpkeep: (any StorageUpkeep)? = nil,
                onReportedChange: @escaping @Sendable (Reading) -> Void = { _ in },
                retryTicks: AsyncStream<Void>? = nil,
                persistRetryDelays: [Duration] = [.seconds(1), .seconds(5)],
                logger: Logger = Logger(label: "HomeManager"),
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
        self.log = logger
        let deliveries = DeliveryQueue(sender: notificationSender)
        self.deliveries = deliveries
        self.journal = journal
        self.commandCache = commandCache
        self.storageUpkeep = storageUpkeep
        self.onReportedChange = onReportedChange
        self.getAdapter = getAdapter
        self.storageRepo = storageRepo
        self.location = location
        self.directory = directory

        let (persistStream, persistQueue) = AsyncStream<PersistJob>.makeStream(bufferingPolicy: .bufferingNewest(Self.persistQueueLimit))
        self.persistQueue = persistQueue
        // Normal priority: a background consumer is starved under load. A slow database still never delays a
        // command, because the queue is a separate task that commands only yield into (ADR-004).
        Task.detached { [storageRepo, log] in
            for await job in persistStream {
                await Self.persist(job, in: storageRepo, retryDelays: persistRetryDelays, log: log)
            }
        }

        let ticks = retryTicks ?? Self.timerRetryTicks()
        // Weak: the loop must not keep the manager alive; it ends with the manager or with the ticks.
        Task.detached(priority: .low) { [weak self] in
            for await _ in ticks {
                guard let self else { return }
                let queued = await self.popAllFailedActions()
                for (action, attempt, runId, heating, intent) in queued {
                    self.log.debug("Performing failed action again: \(action) [attempt \(attempt + 1)/\(Self.maxAttempts)]")
                    await self.perform(action, attempt: attempt, runId: runId, heating: heating, intent: intent)
                }
            }
        }
    }

    deinit {
        // Ends the persist consumer, so a manager that is gone leaves no task behind.
        persistQueue.finish()
    }

    /// Production retry cadence: a tick every 5s (the shared timer aligns its first tick to the next
    /// minute boundary).
    private static func timerRetryTicks() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let timer = Task.detached(priority: .low) {
            for await _ in Timer.publish(every: .seconds(5)) {
                continuation.yield(())
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in timer.cancel() }
        return stream
    }

    /// Remembers the last stored state of every entity, so the adapter's resync after a start is no change.
    /// Run once at start, before the first report is processed; a failed load leaves no state remembered.
    ///
    /// - Parameter sleep: Waits out `timeout`; stands in for `Task.sleep` so tests need no real time.
    public func loadCurrentStates(timeout: Duration,
                                  sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async {
        // Unstructured tasks race, so a query that ignores cancellation cannot hold up the start; the first answer wins.
        let (outcomes, outcomeSink) = AsyncStream<Result<[EntityStorageItem], any Error>>.makeStream()
        let query = Task { [storageRepo] in
            do {
                outcomeSink.yield(.success(try await storageRepo.getAllCurrent()))
            } catch {
                outcomeSink.yield(.failure(error))
            }
        }
        let timer = Task {
            do {
                try await sleep(timeout)
                outcomeSink.yield(.failure(LoadTimeout()))
            } catch {
                // cancelled because the query answered first
            }
        }
        var iterator = outcomes.makeAsyncIterator()
        // No task finishes the stream, so it ends without an answer only when the start itself is cancelled.
        let outcome = await iterator.next() ?? .failure(CancellationError())
        outcomeSink.finish()
        query.cancel()
        timer.cancel()

        await loadDecisionState()

        switch outcome {
        case .success(let stored):
            // a report that arrived during the load is newer than the stored state
            for item in stored where currentStates[item.key] == nil {
                currentStates[item.key] = item
                // the stored time of the last report counts for the throttle: a restart does not write at once
                lastReportQueued[item.key] = item.lastReport
            }
            log.info("Loaded the stored entity states", metadata: ["count": "\(stored.count)"])
            await loadRecentReadings(of: stored)
        case .failure(let error):
            log.critical("Started without the stored entity states, replays count as changes until each entity changes", metadata: ["error": "\(error)"])
        }
    }

    private struct LoadTimeout: Error {}

    /// Loads what the automations decide on and the database alone holds: the last command per radiator. A failed read leaves it empty and logs; the decision then runs without it.
    private func loadDecisionState() async {
        for write in await journal.lastHeatingWrites() {
            guard let radiator = write.key.function, lastWrites[radiator] == nil else { continue }
            lastWrites[radiator] = write
        }
    }

    /// Remembers the changes of the last `readingRetention` of every entity that changed within it, so the rise a
    /// decision looks for survives a restart. A failed read leaves that entity without history.
    private func loadRecentReadings(of stored: [EntityStorageItem]) async {
        let cutoff = Date().addingTimeInterval(-Self.readingRetention)
        for item in stored where item.timestamp >= cutoff {
            do {
                let history = try await storageRepo.getHistory(for: item.key, startDate: cutoff, endDate: nil, cursor: nil, limit: Self.readingLimit)
                // changes reported while the load ran are newer and already in front
                let known = Set((recentReadings[item.key] ?? []).map { Self.microseconds($0.timestamp) })
                recentReadings[item.key, default: []] += history.filter { !Self.isKnown($0.timestamp, in: known) }
            } catch {
                log.error("Failed to load the recent readings", metadata: ["key": "\(item.key)", "error": "\(error)"])
            }
        }
    }

    /// A timestamp at the precision of the database (`DATETIME(6)`). The MySQL driver cuts the sub-microsecond digits
    /// off on write (it does not round), so this cuts them off too; the date read back can then still be one
    /// microsecond lower through floating point, which `isKnown` tolerates.
    nonisolated private static func microseconds(_ date: Date) -> Int64 {
        let seconds = date.timeIntervalSince1970
        let whole = seconds.rounded(.towardZero)
        return Int64(whole) * 1_000_000 + Int64((seconds - whole) * 1_000_000)
    }

    /// Whether `date` is one of the `known` timestamps, up to the one microsecond of the round trip through the database.
    nonisolated private static func isKnown(_ date: Date, in known: Set<Int64>) -> Bool {
        let value = microseconds(date)
        return known.contains(value) || known.contains(value - 1) || known.contains(value + 1)
    }

    public func getCurrentEntity(with key: PropertyKey) async throws -> EntityStorageItem {
        if let item = currentStates[key] {
            return item
        }
        // Memory only, so a decision never waits for the database: an entity neither loaded at the start nor
        // reported since is unknown.
        throw OptionalError.notFound
    }

    public func lastReports() -> [String: Date] {
        Dictionary(uniqueKeysWithValues: lastReportBySource.map { ($0.key.rawValue, $0.value) })
    }

    public func lastReport(of key: PropertyKey) -> Date? {
        currentStates[key]?.lastReport
    }

    public func getCurrentEntities(with keys: [PropertyKey]) async -> [EntityStorageItem] {
        keys.compactMap { currentStates[$0] }
    }

    public func lastReport(ofAny keys: [PropertyKey]) async -> Date? {
        keys.compactMap { currentStates[$0]?.lastReport }.max()
    }

    public func lastHeatingWrite(ofAny functions: [FunctionID]) async -> ActionLogItem? {
        functions.compactMap { lastWrites[$0] }.max { $0.timestamp < $1.timestamp }
    }

    public func queuedRetry(ofAny keys: [PropertyKey]) async -> HomeManagableAction? {
        keys.lazy.compactMap { self.failedActions[$0]?.action }.first
    }

    public func lastHeatingWrite(of radiator: FunctionID) async -> ActionLogItem? {
        lastWrites[radiator]
    }

    public func getAllEntitiesLive() async throws -> [EntityStorageItem] {
        log.info("getAllEntitiesLive() — starting distributed actor call")
        let start = ContinuousClock.now
        let entities = try await getAdapter().get(with: log).getAllEntitiesLive()
        let duration = start.duration(to: .now)
        log.info("getAllEntitiesLive() — returned \(entities.count) entities in \(duration)")
        return entities
    }

    public func resolve(_ query: FunctionQuery) async -> [PropertyKey] {
        await directory.keys(matching: query)
    }

    public func place(of key: PropertyKey) async -> Place? {
        await directory.place(of: key)
    }

    public func homeID(named name: HomeName) async -> HomeID? {
        await directory.levels().homeID(named: name)
    }

    public func roomID(home: HomeName, room: RoomName) async -> RoomID? {
        await directory.levels().roomID(home: home, room: room)
    }

    public func query(_ kinds: [CharacteristicsType], origin: Origin) async throws -> Int {
        let items = try await getAdapter().get(with: log).read(kinds: kinds)
        for item in items {
            await feed(item, origin: origin)
        }
        return items.count
    }

    public func feed(_ item: EntityStorageItem, origin: Origin) async {
        var item = item
        item.origin = origin
        // The place is resolved once, here, from the directory in memory, and travels with the reading.
        guard let place = await directory.place(of: item.key) else {
            log.warning("A read value of a property the directory does not know is dropped", metadata: ["key": "\(item.key)", "type": "\(item.key.type.rawValue)"])
            return
        }
        onReportedChange(Reading(item, place: place))
    }

    public func listThermostats() async throws -> [Thermostat] {
        try await getAdapter().get(with: log).listThermostats()
    }

    public func readThermostat(_ thermostat: Thermostat) async throws -> [EntityStorageItem] {
        try await getAdapter().get(with: log).readThermostat(thermostat)
    }

    public func perform(_ action: HomeManagableAction) async {
        // Only a command that is really attempted supersedes anything: a cancelled run's skipped command must not
        // count as the newest intent, or it would drop a queued retry and a still running command's bookkeeping.
        guard !Task.isCancelled else {
            log.debug("Skipping action of a cancelled run: [\(action)]")
            return
        }
        // Round values to prevent excessive HomeKit updates
        let roundedAction = action.rounded()
        let intent = (newestIntent[roundedAction.key] ?? 0) &+ 1
        newestIntent[roundedAction.key] = intent
        await perform(roundedAction, attempt: 0, runId: AutomationRunContext.runId, heating: HeatingWriteContext.current, intent: intent)
    }

    /// - Parameter runId: Passed explicitly because the retry loop runs detached, without the
    ///   `AutomationRunContext` task local of the original run; `heating` likewise for `HeatingWriteContext`.
    private func perform(_ action: HomeManagableAction, attempt: Int, runId: UUID?, heating: HeatingWriteReason?, intent: UInt64) async {
        // Cancellation is honoured at command boundaries only: a superseded automation run must not
        // start further commands, but a command that already started always runs to completion (see
        // the shield below). Checked before logging so a skipped command produces no log entry.
        guard !Task.isCancelled else {
            log.debug("Skipping action of a cancelled run: [\(action)]")
            return
        }
        // A new command supersedes the queued retry of its entity, also as a duplicate: the newest intent wins.
        if attempt == 0 {
            failedActions[action.key] = nil
        } else if newestIntent[action.key] != intent {
            log.debug("Dropping the retry of a superseded command: [\(action)]")
            return
        }

        // Log action and check if it's a duplicate (cache hit)
        let hasCacheHit = await commandCache.isDuplicate(action)
        let entry = ActionLogItem(action: action,
                                  status: hasCacheHit ? .cacheHit : .executed,
                                  runId: runId,
                                  reason: heating)
        journal.recordCommand(entry)
        log.info("Command", metadata: [
            "key": "\(action.key)",
            "action": "\(action.actionName)",
            "reason": "\(heating?.rawValue ?? "none")",
            "run": "\(runId?.uuidString ?? "none")",
            "cacheHit": "\(hasCacheHit)"
        ])

        if hasCacheHit {
            return
        }
        // The command in flight makes the cached state of the entity unknown: an opposite command that follows
        // before this one is echoed must not be skipped as a duplicate.
        await commandCache.forget(action.key)

        // Not a cache hit - execute the action
        log.debug("Executing action: [\(action)]")

        do {
            let adapter = try await getAdapter().get(with: log)

            // Shield the in-flight command from the caller's cancellation: an unstructured task
            // inherits priority, task locals and actor isolation but not cancellation, so a
            // cancelled run can no longer abort the remote call mid-flight and leave a device half
            // configured. The remote call brings its own timeout, so this cannot hang forever.
            let command = Task { try await adapter.perform(action) }
            try await command.value

            liveness.recordCommandSuccess(at: Date())
            if newestIntent[action.key] == intent {
                // Only the newest command that reached the device may deduplicate its successors.
                await commandCache.markExecuted(action)
                // `lastWrites` is keyed per radiator, the intent per characteristic: only move forward in time.
                if entry.isExecutedHeatingWrite, let radiator = entry.key.function,
                   (lastWrites[radiator]?.timestamp ?? .distantPast) <= entry.timestamp {
                    lastWrites[radiator] = entry
                }
            }
        } catch {
            liveness.recordCommandFailure(error, at: Date())
            journal.markCommandFailed(entry.id)
            let key = action.key

            if let entity = await currentEntity(with: key) {
                log.error("Current state of the property of a failed action", metadata: ["key": "\(key)", "state": "\(entity)"])
            }
            log.error("Failed to perform action", metadata: ["key": "\(key)", "action": "\(action)", "attempt": "\(attempt + 1)/\(Self.maxAttempts)", "error": "\(error)"])

            let nextAttempt = attempt + 1
            if newestIntent[key] != intent {
                log.debug("Not retrying a command a newer one superseded: [\(action)]")
            } else if nextAttempt < Self.maxAttempts {
                failedActions[key] = (action, nextAttempt, runId, heating, intent)
            } else {
                log.critical("Giving up on action", metadata: ["action": "\(action)", "attempts": "\(Self.maxAttempts)"])
            }
        }
    }

    public func queuedRetry(of key: PropertyKey) async -> HomeManagableAction? {
        failedActions[key]?.action
    }

    public func trigger(scene sceneName: String) async {
        // No explicit cache reset here: executing a scene changes the affected devices, and those
        // per-characteristic changes echo back through the adapter into `addEntityHistory`, where
        // `invalidateContradictedCommands(for:)` resets any cached command they contradict. This is
        // the same path that handles scenes activated from outside the server, so both are covered
        // uniformly without the server needing to know a scene's entity membership.
        log.info("Triggering scene '\(sceneName)' — starting distributed actor call")
        let start = ContinuousClock.now
        do {
            try await getAdapter().get(with: log).trigger(scene: sceneName)
            liveness.recordCommandSuccess(at: Date())
            let duration = start.duration(to: .now)
            log.info("Triggering scene '\(sceneName)' — completed in \(duration)")
        } catch {
            liveness.recordCommandFailure(error, at: Date())
            let duration = start.duration(to: .now)
            log.error("Failed to trigger scene '\(sceneName)' after \(duration)\n\(error)")
        }
    }

    public func reportState(_ key: PropertyKey, value: Value, origin: Origin, at timestamp: Date?, ifCurrent: @Sendable (EntityStorageItem?) -> Bool) async throws -> StateChange? {
        // Like `perform`: a run that was superseded must not change state any more. Checked on this actor, so it is
        // atomic with the write: the lane cancels the old run before the new one starts.
        try Task.checkCancellation()
        guard key.isServerOwned else { throw ReportError.notServerOwned(key) }
        guard let item = EntityStorageItem(key: key, timestamp: timestamp ?? now(), value: value, origin: origin) else {
            throw ReportError.valueDoesNotFit(key)
        }
        // Where the property stands is read before the atomic section below, which has no suspension point.
        let place = await directory.place(of: key)
        try Task.checkCancellation()
        // The caller's precondition is part of that section: it sees the state this report replaces.
        guard ifCurrent(currentStates[key]) else { return nil }
        // A value measured before (or at) the state's time is a late or repeated reading: it must not overwrite the
        // newer state. It counts as a replay (state unchanged, report time noted).
        if let timestamp, let current = currentStates[key], timestamp <= current.timestamp {
            let reportedAt = now()
            lastReportBySource[origin] = reportedAt
            currentStates[key]?.lastReport = reportedAt
            queueLastReportIfDue(of: key, at: reportedAt)
            return StateChange(item: currentStates[key] ?? current, changed: false)
        }
        // No suspension point between the check, the state, the persist, the emit and the read-back: the state holds
        // before the event reaches the stream, two reports of one entity cannot interleave, and the answer is the
        // state this report left, not one a later report changed.
        let changed = record(item)
        if let changed {
            if let place {
                onReportedChange(Reading(changed, place: place))
            } else {
                log.warning("A reported state of a property the directory does not know reaches no automation", metadata: ["key": "\(key)"])
            }
        }
        guard let answer = currentStates[key].flatMap({ StateChange(item: $0, changed: changed != nil) }) else {
            log.error("Failed to read the state that was just set", metadata: ["key": "\(key)"])
            throw CoreCommandError.stateUnreadable(key)
        }
        await invalidateContradictedCommands(for: item)
        return answer
    }

    public func states(of type: CharacteristicsType) async -> [EntityStorageItem] {
        currentStates.values.filter { $0.key.type == type }
    }

    @discardableResult
    public func addEntityHistory(_ item: EntityStorageItem) async -> Bool {
        // A dropped report says nothing about the device now, so it must not reset a cached command.
        let isStale = isOlderHomeKitReport(item)
        let changed = record(item) != nil
        // A state that contradicts a cached command (a scene or manual change outside the server) resets it, so the
        // automation that runs next may re-issue it. Done before returning, so the cache is reset before that run.
        // Relies on no `.change`-triggered automation commanding its own trigger entity: the `changed` gate would
        // not re-run it after the reset.
        if !isStale {
            await invalidateContradictedCommands(for: item)
        }
        return changed
    }

    private func invalidateContradictedCommands(for item: EntityStorageItem) async {
        let invalidatedActions = await commandCache.invalidateContradictedCommands(for: item)
        if !invalidatedActions.isEmpty {
            log.info("Invalidated cached commands due to state drift", metadata: ["key": "\(item.key)", "count": "\(invalidatedActions.count)", "actions": "\(invalidatedActions)"])
        }
    }

    /// Sets the state and queues it for the database, all in one synchronous section: no suspension point, so
    /// reports of one entity apply, emit and persist in the order they arrive.
    /// - Returns: The stored state when it is a change, `nil` for a value-identical replay.
    private func record(_ item: EntityStorageItem) -> EntityStorageItem? {
        log.debug("Adding entity item to storage", metadata: ["key": "\(item.key)"])
        // Every report from HomeKit counts, a value-identical replay too: it proves HomeKit still delivers.
        // A change of another origin (server, polling job) proves nothing about HomeKit.
        if item.origin == .homekit {
            liveness.recordEvent(at: Date())
        }
        let reportedAt = now()
        lastReportBySource[item.origin] = reportedAt

        // A late answer (a slow resync read) must not overwrite a newer one; the dropped report is neither change nor replay.
        if isOlderHomeKitReport(item) {
            log.debug("Dropping older HomeKit report", metadata: ["key": "\(item.key)"])
            return nil
        }

        // Only the values decide whether this is new information. An unknown entity counts as a
        // change so nothing is ever swallowed on the first sighting.
        guard currentStates[item.key]?.hasSameValue(as: item) != true else {
            // A replay keeps the known state, so its timestamp stays the time of the last change.
            currentStates[item.key]?.lastReport = reportedAt
            queueLastReportIfDue(of: item.key, at: reportedAt)
            return nil
        }
        var state = item
        state.lastReport = reportedAt
        currentStates[item.key] = state
        remember(reading: item)

        // Persist item in the background to avoid blocking automation execution
        enqueue(.change(state))
        // A change is a report like any other: its time goes through the same throttle. The stored change already
        // shows as a report through its own timestamp.
        queueLastReportIfDue(of: item.key, at: reportedAt)
        return state
    }

    /// Only reports of the same source compare, as adapter and server have their own clocks; an equal timestamp is no older.
    private func isOlderHomeKitReport(_ item: EntityStorageItem) -> Bool {
        guard item.origin == .homekit, let current = currentStates[item.key], current.origin == .homekit else { return false }
        return item.timestamp < current.timestamp
    }

    private func queueLastReportIfDue(of key: PropertyKey, at reportedAt: Date) {
        if let queued = lastReportQueued[key], reportedAt.timeIntervalSince(queued) < Self.lastReportWriteInterval { return }
        lastReportQueued[key] = reportedAt
        enqueue(.lastReport(key, reportedAt))
    }

    /// Hands a job to the persist queue and counts what the full queue drops, a time of the last report like a change.
    private func enqueue(_ job: PersistJob) {
        switch persistQueue.yield(job) {
        case .dropped(let dropped):
            droppedPersistItems += 1
            if droppedPersistItems == 1 || droppedPersistItems.isMultiple(of: 500) {
                log.warning("Persist queue full, dropping jobs", metadata: ["dropped": "\(droppedPersistItems)", "key": "\(dropped.key)"])
            }
        case .enqueued(let remaining) where droppedPersistItems > 0 && remaining >= Self.persistQueueLimit / 2:
            log.notice("Persist queue draining again after dropping jobs", metadata: ["dropped": "\(droppedPersistItems)"])
            droppedPersistItems = 0
        default:
            break
        }
    }

    /// Retries inside the serial queue instead of forgetting the current state: a forgotten state would make
    /// the next identical replay count as a change and trigger automations again.
    nonisolated private static func persist(_ job: PersistJob, in storageRepo: StorageRepository, retryDelays: [Duration], log: Logger) async {
        var attempt = 0
        while true {
            do {
                switch job {
                case .change(let item): try await persistOnce(item, in: storageRepo)
                case .lastReport(let key, let date): try await storageRepo.recordLastReport(of: key, at: date)
                }
                return
            } catch {
                guard attempt < retryDelays.count else {
                    log.critical("Failed to persist entity item, giving up", metadata: ["key": "\(job.key)", "attempts": "\(attempt + 1)", "error": "\(error)"])
                    return
                }
                log.warning("Failed to persist entity item, retrying", metadata: ["key": "\(job.key)", "error": "\(error)"])
                try? await Task.sleep(for: retryDelays[attempt])
                attempt += 1
            }
        }
    }

    nonisolated private static func persistOnce(_ item: EntityStorageItem, in storageRepo: StorageRepository) async throws {
        // Skip a state the database already holds: it keeps a retry from saving a state twice, and covers
        // a start whose load of the stored states failed, so the adapter's resync counted as changes.
        if let currentItem = try await storageRepo.getCurrent(item.key), currentItem.hasSameValue(as: item) {
            return
        }
        try await storageRepo.add(item)
    }

    public func getLocation(of home: HomeName) async -> Location? {
        return await location.location(of: home)
    }

    private func remember(reading item: EntityStorageItem) {
        let cutoff = item.timestamp.addingTimeInterval(-Self.readingRetention)
        var readings = recentReadings[item.key] ?? []
        readings.insert(item, at: 0)
        readings.removeAll { $0.timestamp < cutoff }
        if readings.count > Self.readingLimit { readings.removeLast(readings.count - Self.readingLimit) }
        recentReadings[item.key] = readings
    }

    public func getEntityHistory(with key: PropertyKey, since: Date) async -> [EntityStorageItem] {
        (recentReadings[key] ?? []).filter { $0.timestamp >= since }
    }

    public func getEntityHistory(with keys: [PropertyKey], since: Date) async -> [EntityStorageItem] {
        keys.flatMap { key in (recentReadings[key] ?? []).filter { $0.timestamp >= since } }
            .sorted { $0.timestamp > $1.timestamp }
    }

    public func getFullEntityHistory(with key: PropertyKey, limit: Int) async -> [EntityStorageItem] {
        await getFullEntityHistory(with: [key], limit: limit)
    }

    public func getFullEntityHistory(with keys: [PropertyKey], limit: Int) async -> [EntityStorageItem] {
        guard !keys.isEmpty else { return [] }
        let recent = keys.flatMap { recentReadings[$0] ?? [] }
        var stored: [EntityStorageItem] = []
        do {
            stored = try await storageRepo.getHistory(forAny: keys, startDate: nil, limit: limit)
        } catch {
            log.error("Failed to read the entity history", metadata: ["keys": "\(keys)", "error": "\(error)"])
        }
        var known: [PropertyKey: Set<Int64>] = [:]
        for item in recent { known[item.key, default: []].insert(Self.microseconds(item.timestamp)) }
        let merged = recent + stored.filter { !Self.isKnown($0.timestamp, in: known[$0.key] ?? []) }
        return Array(merged.sorted { $0.timestamp > $1.timestamp }.prefix(limit))
    }

    public func lastNotificationDate(id: String) async -> Date? {
        await deliveries.lastPushDate(id: id)
    }

    /// Every alert push, and every Live Activity delivery that carries an alert and an id, is one journal entry,
    /// linked to the run that sent it.
    nonisolated private static func record(_ delivery: Delivery, in journal: Journal) {
        let entry: (title: String, message: String, id: String)
        switch delivery {
        case let .push(title, message, id, _, _):
            entry = (title, message, id)
        case let .liveActivity(_, _, options, id?):
            guard let alert = options.alert else { return }
            entry = (alert.title, alert.body, id)
        default:
            return
        }
        journal.recordPush(JournalPush(runId: AutomationRunContext.runId, title: entry.title, message: entry.message, pushId: entry.id))
    }

    public func deliver(_ delivery: Delivery) async {
        Self.record(delivery, in: journal)
        await deliveries.deliver(delivery)
    }

    /// Lets the server say it is degraded for a reason that is not HomeKit and that makes the process unhealthy: the reason
    /// shows in ``homeKitHealth()``, so `/health` answers 503. A degradation of HomeKit itself goes first. The reason of a
    /// scheduled job that is `serverDegraded` comes in here; a merely degraded job does not (see ``setAlertReason(_:)``).
    public func setServerDegradedReason(_ reason: @escaping @Sendable () async -> String?) {
        serverDegradedReason = reason
    }

    /// Lets the server raise an alert for a reason that is not HomeKit and that does not make the process unhealthy: the
    /// reason shows in ``alertHealth()``, so the `HealthCheck` automation pings `/fail`, while `/health` stays 200. The
    /// reason of every degraded or server-degraded job comes in here.
    public func setAlertReason(_ reason: @escaping @Sendable () async -> String?) {
        alertReason = reason
    }

    public func homeKitHealth() async -> HomeKitHealth {
        let health = liveness.evaluate(isConnected: await getAdapter() != nil, at: Date())
        if case .degraded = health { return health }
        if let reason = await serverDegradedReason?() { return .degraded(reason: reason) }
        return health
    }

    public func alertHealth() async -> HomeKitHealth {
        let health = liveness.evaluate(isConnected: await getAdapter() != nil, at: Date())
        if case .degraded = health { return health }
        if let reason = await alertReason?() { return .degraded(reason: reason) }
        if let reason = await serverDegradedReason?() { return .degraded(reason: reason) }
        return health
    }

    public func performStorageUpkeep(_ step: StorageUpkeepStep, now: Date) async throws {
        try await storageUpkeep?.perform(step, now: now)
    }

    private func popAllFailedActions() -> [(action: HomeManagableAction, attempt: Int, runId: UUID?, heating: HeatingWriteReason?, intent: UInt64)] {
        let queued = Array(failedActions.values)
        failedActions.removeAll()
        return queued
    }
}
