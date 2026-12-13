//
//  AppStorage.swift
//  HomeAutomation
//
//  Created by Julian Kahnert on 01.02.25.
//

import Adapter
import HAApplicationLayer
import HAImplementations
import HAModels
import Shared
import StarActorSystem
import Vapor

private let homeEvents = AsyncStream.makeStream(of: HomeInput.self)

 extension Application {
     var entityStorageDbRepository: EntityStorageDbRepository {
         EntityStorageDbRepository(database: { self.db })
     }

     var deviceDirectory: DeviceDirectoryDbStore {
         DeviceDirectoryDbStore(database: { self.db })
     }

     var homekitInventoryRepository: HomekitInventoryDbRepository {
         HomekitInventoryDbRepository(database: { self.db })
     }

     var journalRepository: JournalDbRepository {
         JournalDbRepository(database: { self.db })
     }

    private struct HomeEventsStreamKey: StorageKey {
        typealias Value = AsyncStream<HomeInput>
    }

    var homeEventsStream: AsyncStream<HomeInput> {
        get {
            self.storage[HomeEventsStreamKey.self] ?? homeEvents.stream
        }
        set {
            self.storage[HomeEventsStreamKey.self] = newValue
        }
    }

     private struct HomeEventsContinuationKey: StorageKey {
         typealias Value = AsyncStream<HomeInput>.Continuation
     }

     var homeEventsContinuation: AsyncStream<HomeInput>.Continuation {
         get {
             self.storage[HomeEventsContinuationKey.self] ?? homeEvents.continuation
         }
         set {
             self.storage[HomeEventsContinuationKey.self] = newValue
         }
     }

     private struct StarActorSystemKey: StorageKey {
         typealias Value = StarActorSystem
     }

     var starActorSystem: StarActorSystem {
         get {
             guard let value = self.storage[StarActorSystemKey.self] else {
                 preconditionFailure("StarActorSystemKey was not set before it was read")
             }
             return value
         }
         set {
             self.storage[StarActorSystemKey.self] = newValue
         }
     }

     private struct HomeManagerKey: StorageKey {
         typealias Value = HomeManagable
     }

     var homeManager: HomeManagable {
         get {
             guard let value = self.storage[HomeManagerKey.self] else {
                 preconditionFailure("HomeManagerKey was not set before it was read")
             }
             return value
         }
         set {
             self.storage[HomeManagerKey.self] = newValue
         }
     }

     private struct AutomationServiceKey: StorageKey {
         typealias Value = AutomationService
     }

     var automationService: AutomationService {
         get {
             guard let value = self.storage[AutomationServiceKey.self] else {
                 preconditionFailure("AutomationServiceKey was not set before it was read")
             }
             return value
         }
         set {
             self.storage[AutomationServiceKey.self] = newValue
         }
     }

     private struct PushServiceKey: StorageKey {
         typealias Value = PushNotifcationService
     }

     /// The push service, set at start; `nil` in a test application without one.
     var pushService: PushNotifcationService? {
         get { self.storage[PushServiceKey.self] }
         set { self.storage[PushServiceKey.self] = newValue }
     }

     private struct StorageReaderKey: StorageKey {
         typealias Value = any StorageRepository
     }

     /// Where the API layer reads entity states and history: the database, unless a test brings its own.
     var storageReader: any StorageRepository {
         get {
             self.storage[StorageReaderKey.self] ?? entityStorageDbRepository
         }
         set {
             self.storage[StorageReaderKey.self] = newValue
         }
     }

     private struct HistoryStoreKey: StorageKey {
         typealias Value = any HistoryQueryStore
     }

     /// Where `POST /history/query` reads the stored changes of a property: the storage reader when it can page that way
     /// (the database does), unless a test brings its own.
     var historyStore: any HistoryQueryStore {
         get {
             self.storage[HistoryStoreKey.self] ?? (storageReader as? any HistoryQueryStore) ?? entityStorageDbRepository
         }
         set {
             self.storage[HistoryStoreKey.self] = newValue
         }
     }

     private struct HistoryEntryBudgetKey: StorageKey {
         typealias Value = Int
     }

     /// The entries one `POST /history/query` returns across all keys (100 000); a test lowers it.
     var historyEntryBudget: Int {
         get { self.storage[HistoryEntryBudgetKey.self] ?? 100_000 }
         set { self.storage[HistoryEntryBudgetKey.self] = newValue }
     }

     private struct FunctionDirectoryKey: StorageKey {
         typealias Value = any FunctionDirectory
     }

     /// Where the API layer asks which properties a query fits now: the directory in memory, the same one the core
     /// resolves the queries of the automations against. Empty until the server has an inventory.
     var functionDirectory: any FunctionDirectory {
         get {
             self.storage[FunctionDirectoryKey.self] ?? EmptyFunctionDirectory()
         }
         set {
             self.storage[FunctionDirectoryKey.self] = newValue
         }
     }

     private struct DeviceCatalogKey: StorageKey {
         typealias Value = DeviceCatalog
     }

     /// Where the API layer reads devices, their values and histories: directory and database, unless a test brings its own.
     var deviceCatalog: DeviceCatalog {
         get {
             self.storage[DeviceCatalogKey.self] ?? DeviceCatalog(directory: deviceDirectory, store: entityStorageDbRepository, now: { Date() })
         }
         set {
             self.storage[DeviceCatalogKey.self] = newValue
         }
     }

     private struct JournalReaderKey: StorageKey {
         typealias Value = any JournalStore
     }

     /// Where the API layer reads runs, commands and pushes.
     var journalReader: any JournalStore {
         get {
             self.storage[JournalReaderKey.self] ?? journalRepository
         }
         set {
             self.storage[JournalReaderKey.self] = newValue
         }
     }

     private struct CommandPortKey: StorageKey {
         typealias Value = any CommandPort
     }

     /// The API layer's only way to write into the core: commands enter the event loop through the event stream.
     var commandPort: any CommandPort {
         get {
             self.storage[CommandPortKey.self] ?? EventFlowCommandPort(sink: homeEventSink, unmatchedQueries: { [self] queries in
                 // Each query is resolved once against the directory in memory (the last inventory): one without a hit
                 // is a device that is missing or named differently, not a state of the adapter's connection.
                 var missing: [FunctionQuery] = []
                 for query in queries where await functionDirectory.keys(matching: query).isEmpty { missing.append(query) }
                 return missing
             })
         }
         set {
             self.storage[CommandPortKey.self] = newValue
         }
     }

     private struct ConfigReaderKey: StorageKey {
         typealias Value = any ConfigReading
     }

     /// Where the API layer reads the deployed configuration.
     var configReader: any ConfigReading {
         get {
             self.storage[ConfigReaderKey.self] ?? ConfigDbRepository(database: { self.db })
         }
         set {
             self.storage[ConfigReaderKey.self] = newValue
         }
     }

     private struct EventLoopGaugeKey: StorageKey {
         typealias Value = EventLoopGauge
     }

     var eventLoopGauge: EventLoopGauge {
         if let gauge = self.storage[EventLoopGaugeKey.self] { return gauge }
         let gauge = EventLoopGauge()
         self.storage[EventLoopGaugeKey.self] = gauge
         return gauge
     }

     /// Where producers yield events, so the gauge sees how long they wait.
     var homeEventSink: HomeEventSink {
         HomeEventSink(continuation: homeEventsContinuation, gauge: eventLoopGauge)
     }

     private struct SchedulerKey: StorageKey {
         typealias Value = Scheduler
     }

     var scheduler: Scheduler? {
         get {
             self.storage[SchedulerKey.self]
         }
         set {
             self.storage[SchedulerKey.self] = newValue
         }
     }

     private struct HomeEventReceiverKey: StorageKey {
         typealias Value = HomeEventReceiver
     }

     var homeEventReceiver: HomeEventReceiver {
         get {
             guard let value = self.storage[HomeEventReceiverKey.self] else {
                 preconditionFailure("HomeEventReceiverKey was not set before it was read")
             }
             return value
         }
         set {
             self.storage[HomeEventReceiverKey.self] = newValue
         }
     }

     private struct HomeAutomationConfigControllerKey: StorageKey {
         typealias Value = HomeAutomationConfigService
     }

     var homeAutomationConfigService: HomeAutomationConfigService {
         get {
             guard let value = self.storage[HomeAutomationConfigControllerKey.self] else {
                 preconditionFailure("HomeAutomationConfigControllerKey was not set before it was read")
             }
             return value
         }
         set {
             self.storage[HomeAutomationConfigControllerKey.self] = newValue
         }
     }

     private struct AuthTokenKey: StorageKey {
         typealias Value = String
     }

     var authToken: String {
         get {
             guard let value = self.storage[AuthTokenKey.self] else {
                 preconditionFailure("AuthTokenKey was not set before it was read")
             }
             return value
         }
         set {
             self.storage[AuthTokenKey.self] = newValue
         }
     }

     private struct AuthDisabledKey: StorageKey {
         typealias Value = Bool
     }

     var authDisabled: Bool {
         get {
             self.storage[AuthDisabledKey.self] ?? false
         }
         set {
             self.storage[AuthDisabledKey.self] = newValue
         }
     }
 }
