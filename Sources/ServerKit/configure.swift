import Adapter
import APNS
@preconcurrency import APNSCore
import APNSURLSession
import CoreFoundation
import FluentMySQLDriver
import HAApplicationLayer
import HAHomeKitModels
import HAImplementations
import HAModels
import Logging
import Shared
import StarActorSystem
import Vapor
import VaporAPNS

// configures your application
public func configure(_ app: Application, plugins: [any ServerPlugin] = []) async throws {

    // change time zone if it is set as the TZ environment variable
    // ATTENTION: DO NOT USE TimeZone.current before this! I will not change after first use
    if let timeZoneString = Environment.get("TZ") {
        setenv("TZ", timeZoneString, 1)
        CFTimeZoneResetSystem()
    }
    let gitCommit = (try? String(contentsOfFile: "git-commit", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "unknown"
    app.logger.info("Git commit: \(gitCommit)")
    app.logger.info("Using timezone: \(TimeZone.current.description)")
    app.logger.info("Using environment: \(app.environment.name) (isRelease: \(app.environment.isRelease))")

    // MARK: - authentication setup

    #if DEBUG
    let authDisabled = Environment.get("AUTH_DISABLED") == "true"
    let authToken: String

    if authDisabled {
        app.logger.warning("🔓 Authentication DISABLED - THIS SHOULD ONLY BE USED FOR DEBUGGING")
        authToken = "" // Not used when disabled
    } else {
        guard let token = Environment.get("AUTH_TOKEN"), !token.isEmpty else {
            fatalError("""
                ❌ FATAL: AUTH_TOKEN environment variable is required when authentication is enabled.

                To fix this:
                1. Set AUTH_TOKEN environment variable: export AUTH_TOKEN="your-secure-token"
                2. OR disable auth for debugging: export AUTH_DISABLED=true

                Generate a secure token: openssl rand -base64 32
                """)
        }
        authToken = token
        app.logger.info("✅ Authentication enabled with token from AUTH_TOKEN")
    }
    #else
    // RELEASE: Always require authentication
    guard let authToken = Environment.get("AUTH_TOKEN"), !authToken.isEmpty else {
        fatalError("""
            ❌ FATAL: AUTH_TOKEN environment variable is required in release builds.
            Generate a secure token: openssl rand -base64 32
            """)
    }
    let authDisabled = false
    app.logger.info("✅ Authentication enabled with token from AUTH_TOKEN")
    #endif

    app.authToken = authToken
    app.authDisabled = authDisabled

    // MARK: - env parsing

    #if DEBUG
    // Mock APNS Client for DEBUG builds
    final class MockAPNSClient: APNSClientProtocol, Sendable {
        private let logger: Logger

        init(logger: Logger) {
            self.logger = logger
        }

        func send(_ request: APNSRequest<some APNSMessage>) async throws -> APNSResponse {
            logger.debug("📱 [MOCK APNS] Would send notification to device token")
            return APNSResponse(apnsID: UUID(), apnsUniqueID: nil)
        }

        func shutdown() async throws {
            logger.debug("🔕 [MOCK APNS] Shutdown called")
        }
    }
    #endif

    // MARK: - database setup

    // The stock MySQL image ships an auto-generated self-signed certificate, so full
    // verification cannot be the default without breaking every docker-compose deployment.
    // Deployments that reach the database over anything but a private container network
    // should set DATABASE_TLS_VERIFY=true (and provide a trusted certificate).
    var tlsConfiguration = TLSConfiguration.makeClientConfiguration()
    if Environment.get("DATABASE_TLS_VERIFY") == "true" {
        tlsConfiguration.certificateVerification = .fullVerification
        app.logger.info("✅ Database TLS certificate verification enabled (DATABASE_TLS_VERIFY=true)")
    } else {
        tlsConfiguration.certificateVerification = .none
        app.logger.warning("⚠️ Database TLS certificate verification is disabled - set DATABASE_TLS_VERIFY=true if the database is not on a private container network")
    }

    #if DEBUG
    // Local development falls back to the docker-compose defaults.
    let databasePassword = Environment.get("DATABASE_PASSWORD") ?? "vapor_password"
    #else
    // RELEASE: never silently connect with a well-known default password.
    guard let databasePassword = Environment.get("DATABASE_PASSWORD"), !databasePassword.isEmpty else {
        fatalError("❌ FATAL: DATABASE_PASSWORD environment variable is required in release builds.")
    }
    #endif

    app.databases.use(
        DatabaseConfigurationFactory.mysql(
            hostname: Environment.get("DATABASE_HOST") ?? "localhost",
            port: Environment.get("DATABASE_PORT").flatMap(Int.init(_:))
                ?? MySQLConfiguration.ianaPortNumber,
            username: Environment.get("DATABASE_USERNAME") ?? "vapor_username",
            password: databasePassword,
            database: Environment.get("DATABASE_NAME") ?? "vapor_database",
            tlsConfiguration: tlsConfiguration,
            // The driver's default is a single connection per event loop. Every entity write,
            // automation run record and HTTP request queues on it, and a burst of events then
            // outlasts the pool timeout ("Connection request timed out").
            maxConnectionsPerEventLoop: 4,
            connectionPoolTimeout: .seconds(10)
        ), as: .mysql)

    for migration in ServerMigrations.all {
        app.migrations.add(migration)
    }

    // Run migrations automatically
    try await app.autoMigrate()

    // The one-off commands need the database and nothing else: no adapter connection, no jobs, no automations and above
    // all not the writes the server does at its start (`markRunningAsInterrupted`). Whatever the runtime starts keeps
    // using the database while the command ends and the application shuts down ("Core not configured").
    app.asyncCommands.use(HistoryMoveCommand(), as: HistoryMoveCommand.name)
    app.asyncCommands.use(InventoryImportCommand(), as: InventoryImportCommand.name)
    guard startsRuntime(arguments: app.environment.arguments) else { return }

    // MARK: - configure APNS

    #if DEBUG
    // Check if real APNS is requested in DEBUG builds
    let useRealAPNS = Environment.get("ENABLE_APNS_DEBUG") == "true"

    let apnsClient: any APNSClientProtocol & Sendable
    let notificationTopic: String

    if useRealAPNS {
        app.logger.info("✅ Real APNS enabled in DEBUG via ENABLE_APNS_DEBUG=true")

        // Real APNS configuration (same as release)
        notificationTopic = Environment.get("PUSH_NOTIFICATION_TOPIC") ?? "de.juliankahnert.HomeAutomation"
        let notificationPrivateKey = requiredPushPrivateKey()
        let notificationKeyIdentifier = requiredEnvironment("PUSH_NOTIFICATION_KEY_IDENTIFIER")
        let notificationTeamIdentifier = requiredEnvironment("PUSH_NOTIFICATION_TEAM_IDENTIFIER")

        let apnsEnvironment: APNSEnvironment = app.environment == .production ? .production : .development
        app.logger.info("Using apns url \(apnsEnvironment.absoluteURL)")

        let apnsConfig = APNSClientConfiguration(
            authenticationMethod: .jwt(
                privateKey: try .loadFrom(string: notificationPrivateKey),
                keyIdentifier: notificationKeyIdentifier,
                teamIdentifier: notificationTeamIdentifier
            ),
            environment: apnsEnvironment
        )

        await app.apns.containers.use(
            apnsConfig,
            eventLoopGroupProvider: .shared(app.eventLoopGroup),
            responseDecoder: JSONDecoder(),
            requestEncoder: JSONEncoder(),
            as: .default
        )

        apnsClient = await app.apns.client
    } else {
        app.logger.info("🔕 APNS disabled in DEBUG - using mock client (set ENABLE_APNS_DEBUG=true to enable)")
        apnsClient = MockAPNSClient(logger: app.logger)
        notificationTopic = "mock.topic"
    }

    #else
    // RELEASE: Always use real APNS
    let notificationTopic = Environment.get("PUSH_NOTIFICATION_TOPIC") ?? "de.juliankahnert.HomeAutomation"
    let notificationPrivateKey = requiredPushPrivateKey()
    let notificationKeyIdentifier = requiredEnvironment("PUSH_NOTIFICATION_KEY_IDENTIFIER")
    let notificationTeamIdentifier = requiredEnvironment("PUSH_NOTIFICATION_TEAM_IDENTIFIER")

    let apnsEnvironment: APNSEnvironment = app.environment == .production ? .production : .development
    app.logger.info("Using apns url \(apnsEnvironment.absoluteURL)")

    let apnsConfig = APNSClientConfiguration(
        authenticationMethod: .jwt(
            privateKey: try .loadFrom(string: notificationPrivateKey),
            keyIdentifier: notificationKeyIdentifier,
            teamIdentifier: notificationTeamIdentifier
        ),
        environment: apnsEnvironment
    )

    await app.apns.containers.use(
        apnsConfig,
        eventLoopGroupProvider: .shared(app.eventLoopGroup),
        responseDecoder: JSONDecoder(),
        requestEncoder: JSONEncoder(),
        as: .default
    )

    let apnsClient = await app.apns.client
    #endif

    // MARK: - actor system setup

    // Star topology (see ADR-001 in the knowledge base): the server is the hub; the adapter connects to it via an
    // authenticated WebSocket (/adapter/v1 on port 8080). Reconnects are handled entirely by the
    // adapter's transport loop — the server just accepts the latest connection and never terminates.
    let actorSystem = StarActorSystem(name: "server", logger: app.logger)
    app.starActorSystem = actorSystem
    // Resolve the adapter proxy once; HomeManager only gets it while the connection is up.
    let adapterProxy = try HomeKitCommandReceiver.resolve(id: .homeKitCommandReceiver, using: actorSystem)

    // The AdapterBridge is the one part that knows HomeKit's vocabulary: the adapter passes raw reports on, the bridge
    // turns them into changes of the event stream and the commands into raw writes (ADR-012).
    let adapterBridge = AdapterBridge(adapter: AdapterLink(proxy: adapterProxy),
                                      emit: { [sink = app.homeEventSink] in sink.yield($0) })
    // The adapter reports a room change (or an added, removed or renamed accessory); the inventory sync below pulls it.
    let (inventoryChanges, inventoryChanged) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    let eventReceiver = actorSystem.makeActor(id: .homeEventReceiver) {
        HomeEventReceiver(report: { await adapterBridge.receive($0) }, inventoryChanged: { inventoryChanged.yield() }, actorSystem: actorSystem)
    }
    app.homeEventReceiver = eventReceiver
    let bridgedAdapter = BridgedAdapter(actorSystem: actorSystem, bridge: adapterBridge, proxy: adapterProxy)

    // The HomeKit inventory is pulled from the adapter after each connect and once a day. The adapter maps nothing:
    // the types are filled in here, and the bridge learns the addresses from it and hands the adapter the list of
    // types to subscribe.
    // The directory in memory starts from the stored inventory, so the automations see the devices (and a deploy can be
    // checked) before the adapter has connected; the first handshake replaces it.
    do {
        if let stored = try await InventoryFromTable.load(from: app.db) {
            let snapshot = try await app.deviceDirectory.snapshot()
            await adapterBridge.loadDirectory(from: stored.inventory, directory: snapshot)
        }
    } catch {
        app.logger.warning("The stored inventory could not be read, the directory stays empty until the adapter connects", metadata: ["error": "\(error)"])
    }
    app.functionDirectory = adapterBridge
    let inventoryRepository = app.homekitInventoryRepository
    let inventoryStorage = InventoryStorage(replace: { try await inventoryRepository.replace(with: $0, syncedAt: $1) },
                                            directory: app.deviceDirectory,
                                            dumpPath: Environment.get(InventoryDump.environmentKey),
                                            logger: app.logger)
    let inventorySync = HomekitInventorySync(fetch: { [adapterProxy] in
        actorSystem.isConnected ? HomeKitRules.standard.classifying(try await adapterProxy.homeKitInventory()) : nil
    }, store: { inventory, syncedAt in
        await adapterBridge.update(inventory: inventory)
        try await inventoryStorage.store(inventory, at: syncedAt)
        // Rooms, devices and functions of the directory as it is now: this is what the queries of the automations see.
        let snapshot = try await app.deviceDirectory.snapshot()
        await adapterBridge.apply(directory: snapshot)
    })
    let inventoryTask = Task { await inventorySync.run(handshakes: actorSystem.makeHandshakeCompletedStream(), changes: inventoryChanges) }
    app.lifecycle.use(CancelOnShutdown(task: inventoryTask))

    // MARK: - home automation setup

    let loadedConfig = await HomeAutomationConfigService.load(from: { app.db })
    app.homeAutomationConfigService = loadedConfig.service
    let notificationSender = PushNotifcationService(database: { app.db },
                                                    apnsClient: apnsClient,
                                                    notificationTopic: notificationTopic)
    app.pushService = notificationSender

    // Wire up push notifications for CRITICAL log events
    await CriticalLogNotifier.shared.configure(notificationSender: notificationSender)

    let journal = Journal(store: app.journalRepository)
    let location = app.homeAutomationConfigService
    let weatherHours = WeatherHourDbRepository(database: { app.db })
    let homeManager = await HomeManager(getAdapter: {
        actorSystem.isConnected ? bridgedAdapter : nil
    },
                                        storageRepo: app.entityStorageDbRepository,
                                        notificationSender: notificationSender,
                                        location: location,
                                        directory: adapterBridge,
                                        journal: journal,
                                        storageUpkeep: DatabaseStorageUpkeep(entities: app.entityStorageDbRepository,
                                                                             journal: journal,
                                                                             noisyEntityWarner: NoisyEntityWarner(notificationSender: notificationSender)),
                                        onReportedChange: { [sink = app.homeEventSink] reading in
        sink.yield(.change(reading))
    })
    app.homeManager = homeManager
    // Before the event processing job starts and before `.serverStarted`, which reads current states.
    await homeManager.loadCurrentStates(timeout: .seconds(10))
    // Runs still marked `running` belong to a previous server process that died mid-run.
    try await app.journalRepository.markRunningAsInterrupted()
    // The queries of values (battery, temperature, humidity, valves) are automations too: their schedule lives here.
    let builtIns: [any Automatable] = [DatabaseCleanup(), WindowProjection(), QueryValues.sensors(), QueryValues.valves()]
    let automationService = try AutomationService(using: homeManager,
                                                  runs: app.journalRepository,
                                                  automations: loadedConfig.automations,
                                                  builtIns: builtIns,
                                                  repository: app.homeAutomationConfigService)
    app.automationService = automationService
    // The read side (`GET /config`, `/config/automations`) shows the stored row: store the built-ins once when it lacks
    // them, so the app sees and can deactivate them before the first deploy. Not after an incomplete read, which would
    // overwrite a config that is only unreadable for now.
    let storedNames = Set(loadedConfig.automations.map(\.name))
    if loadedConfig.report.isComplete, !builtIns.allSatisfy({ storedNames.contains($0.name) }) {
        do {
            try await automationService.save()
        } catch {
            app.logger.error("Failed to store the built-in automations: \(error)")
        }
    }

    // MARK: - register jobs

    let gauge = app.eventLoopGauge
    let jobs: [any Job] = [
        HomeEventProcessingJob(gauge: gauge,
                               homeEventsStream: app.homeEventsStream,
                               automationService: automationService,
                               homeManager: app.homeManager)
    ]

    let report: @Sendable (PropertyKey, Value, Origin) async throws -> Bool = { [homeManager] in
        try await homeManager.report($0, value: $1, origin: $2)
    }
    let homes: @Sendable () async -> [HomeName] = { [adapterBridge] in await adapterBridge.levels().homes.map(\.name) }
    var scheduledJobs: [any ScheduledJob] = [ClockJob(location: location, homes: homes, homeEventSink: app.homeEventSink),
                                             OutdoorTemperatureJob(location: location,
                                             hours: weatherHours,
                                             homes: homes,
                                                                   outdoorKey: { await homeManager.outdoorTemperatureKey(of: $0) },
                                                                   report: report),
                                             LaneBacklogJob(automationService: automationService, gauge: gauge)]
    let pluginContext = ServerPluginContext(homeManager: homeManager,
                                          logger: app.logger,
                                          jobStateStorage: DbJobStateStorage(database: { app.db }))
    scheduledJobs += await ServerPluginContext.scheduledJobs(of: plugins, context: pluginContext)
    let scheduler = Scheduler(jobs: scheduledJobs)
    app.scheduler = scheduler
    // A `degraded` job alerts (the `HealthCheck` automation pings `/fail`, `alertHealth()`); only a `serverDegraded` job
    // also makes `/health` answer 503 (`homeKitHealth()`).
    await homeManager.setAlertReason { await scheduler.alertReason }
    await homeManager.setServerDegradedReason { await scheduler.serverDegradedReason }
    // Both end with the application: a command that ends right after `configure` (`migrate`) shuts the application
    // down, and a task still reading `app.db` then runs into the cleared storage ("Core not configured").
    let schedulerTask = Task.detached {
        await scheduler.run()
    }
    app.lifecycle.use(CancelOnShutdown(task: schedulerTask))

    let jobsTask = Task.detached {
        await withTaskGroup(of: Void.self) { group in
            for job in jobs {
                group.addTask {
                    await job.run()
                }
            }
            await group.waitForAll()
        }
    }
    app.lifecycle.use(CancelOnShutdown(task: jobsTask))

    // Once per process start; the stream buffers it until the event processing job runs.
    app.homeEventSink.yield(.serverStarted)

    // MARK: - register routes

    // register routes
    // Histories compress well; the app's URLSession decompresses by itself.
    app.http.server.configuration.responseCompression = .enabled
    try routes(app)

    app.logger.notice("StarActorSystem server ready, waiting for adapter on /adapter/v1")
}

/// `serve` (also the default without a command, or with only options) runs the server; every other command is a one-off.
/// A package that passes plugins to ``runServer(plugins:)`` asks this first: a one-off command needs none of them.
public func startsRuntime(arguments: [String]) -> Bool {
    guard let command = arguments.dropFirst().first else { return true }
    return command == "serve" || command.hasPrefix("-")
}

/// The server cannot send pushes without these, so a missing value stops it at startup.
private func requiredEnvironment(_ key: String) -> String {
    guard let value = Environment.get(key) else {
        fatalError("Missing environment variable \(key)")
    }
    return value
}

private func requiredPushPrivateKey() -> String {
    guard let key = String.fromBase64(requiredEnvironment("PUSH_NOTIFICATION_PRIVATE_KEY_BASE64")) else {
        fatalError("PUSH_NOTIFICATION_PRIVATE_KEY_BASE64 is not valid base64")
    }
    return key
}
