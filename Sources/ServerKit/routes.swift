import HAApplicationLayer
import HAImplementations
import HAModels
import OpenAPIRuntime
import OpenAPIVapor
import Shared
import Vapor

func routes(_ app: Application) throws {
    // The version header goes on every response, so it is the outermost middleware.
    app.middleware.use(ApiVersionMiddleware(), at: .beginning)

    // Create auth middleware
    let authMiddleware = TokenAuthenticationMiddleware(
        expectedToken: app.authToken,
        isAuthDisabled: app.authDisabled
    )

    // Apply auth to ALL routes
    let authenticatedRoutes = app.grouped(authMiddleware)

    // Manual routes - now protected
    // Adapter WebSocket transport for the StarActorSystem (see ADR-001 in the knowledge base)
    registerAdapterWebSocket(on: authenticatedRoutes, system: app.starActorSystem)

    registerHealthRoute(on: authenticatedRoutes)

    // The in-memory status of every scheduled job (last run, failures in a row, last error).
    authenticatedRoutes.get("jobs", "status") { req async throws -> [JobStatus] in
        await req.application.scheduler?.jobStatuses ?? []
    }

    authenticatedRoutes.get("config") { req in
        try await req.application.configReader.load()
    }

    authenticatedRoutes.on(.POST, "config", body: .collect(maxSize: "10mb")) { req in
        let configDTO = try req.content.decode(ConfigDTO.self)
        let skipValidation = req.query["skipValidation"] == "true"

        // Names are the identity of lanes, runs and the journal: refused before anything else, skipped validation or not.
        let duplicates = configDTO.automations.duplicates(of: \.automation.name)
        guard duplicates.isEmpty else { throw CoreCommandError.duplicateNames(duplicates) }

        // The command port validates the entities (unless skipped) and deploys in its turn in the event loop; its
        // errors answer as `CoreCommandError` says (422 unknown entities, 503 busy).
        try await req.application.commandPort.deploy(configDTO.automations.map(\.automation), homes: configDTO.homes, skipValidation: skipValidation)

        return configDTO
    }

    // OpenAPI routes - now protected with BOTH auth + request injection
    let requestInjectionMiddleware = OpenAPIRequestInjectionMiddleware()
    let transport = VaporTransport(
        routesBuilder: authenticatedRoutes.grouped(ConditionalGetMiddleware()).grouped(requestInjectionMiddleware)
    )

    let handler = OpenAPIController()
    try handler.registerHandlers(on: transport, configuration: Configuration(dateTranscoder: FractionalDateTranscoder()), middlewares: [ErrorHandlingMiddleware()])
}

extension JobStatus: Content {}
