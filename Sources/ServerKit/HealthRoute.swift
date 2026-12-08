import HAApplicationLayer
import HAImplementations
import HAModels
import Shared
import SQLKit
import StarActorSystem
import Vapor

/// `GET /health` is the one route that looks into the core: it answers whether the process works, not what the house holds.
func registerHealthRoute(on routes: any RoutesBuilder) {
    routes.get("health") { req async throws -> Response in
        guard let sql = req.db as? any SQLDatabase else {
            throw Abort(.internalServerError, reason: "Database does not support SQL queries")
        }
        let system = req.application.starActorSystem
        let homeManager = req.application.homeManager
        let scheduler = req.application.scheduler
        let automationService = req.application.automationService
        let gauge = req.application.eventLoopGauge

        // Race the health checks against a hard timeout so the Docker healthcheck always gets a
        // fast, definitive answer (503 peer-not-up / 504 timeout) instead of hanging.
        // Not a task group: it waits for every child, and a stuck query does not react to cancellation.
        return try await raceTimeout(.seconds(5), timeoutError: { Abort(.gatewayTimeout, reason: "Health check timed out") }, operation: {
            try await sql.raw("SELECT 1").run()

            let configReport = await req.application.homeAutomationConfigService.readReport
            let connectionStatus = system.latestConnectionStatus
            guard connectionStatus == .up else {
                return try unhealthy("Adapter connection status: \(connectionStatus.rawValue)", configReport)
            }

            // A job that failed as often in a row as it tolerates: the reason names it and its last error.
            if let reason = await scheduler?.degradedReason {
                return try unhealthy(reason, configReport)
            }

            // The link can stay up while macOS has cut the adapter off from HomeKit.
            if case .degraded(let reason) = await homeManager.homeKitHealth() {
                return try unhealthy("HomeKit degraded: \(reason)", configReport)
            }
            // Last success per scheduled job, so a dead source is visible (nil until first success).
            let jobs = await scheduler?.lastSuccesses ?? [:]
            let body = HealthDTO(jobs: jobs.mapValues { $0.formatted(.iso8601) },
                                 loopAgeSeconds: gauge.age(),
                                 laneAgeSeconds: await automationService.laneAges(),
                                 lastReports: await homeManager.lastReports().mapValues { $0.formatted(.iso8601) },
                                 configComplete: configReport.isComplete,
                                 skippedAutomations: configReport.skippedAutomations.count)
            let response = Response(status: .ok)
            try response.content.encode(body, as: .json)
            return response
        })
    }
}

/// The 503 answer in the shape of Vapor's error body, plus the config state: an outage must not hide an incomplete config.
private func unhealthy(_ reason: String, _ configReport: ConfigReadReport) throws -> Response {
    let response = Response(status: .serviceUnavailable)
    try response.content.encode(UnhealthyDTO(reason: reason,
                                             configComplete: configReport.isComplete,
                                             skippedAutomations: configReport.skippedAutomations.count), as: .json)
    return response
}

private struct UnhealthyDTO: Content {
    var error = true
    let reason: String
    let configComplete: Bool
    let skippedAutomations: Int
}

/// Body of `GET /health`: the last success of every scheduled job (ISO 8601) and the ages of the event loop and every lane.
struct HealthDTO: Content {
    let jobs: [String: String]
    /// The age of the oldest event the event loop has not finished, in the stream or being handled; 0 when idle.
    let loopAgeSeconds: Double
    /// Per automation: the age of the oldest event its lane has not finished checking; 0 when idle.
    let laneAgeSeconds: [String: Double]
    /// Per reporting source (`homekit`, `server`, a job name): when it last reported, a replay included (ISO 8601).
    /// A source is missing after a restart until its first report.
    let lastReports: [String: String]
    /// `false` when the stored config was not read completely (an unreadable automation, a duplicate name, an unreadable file):
    /// the server then runs without some or all automations and does not write the config back.
    let configComplete: Bool
    /// How many automations of the stored config could not be decoded and are not running.
    let skippedAutomations: Int
}

/// `GET /status`: the adapter link and the in-memory status of every scheduled job (last run, failures in a row, last error).
func registerStatusRoute(on routes: any RoutesBuilder) {
    routes.get("status") { req async throws -> ServerStatus in
        await ServerStatus(adapter: .init(state: req.application.starActorSystem.latestConnectionStatus.statusName),
                           jobs: await req.application.scheduler?.jobStatuses ?? [])
    }
}

extension ServerStatus: Content {}

extension ConnectionStatus {
    /// The state of the adapter link as `GET /status` names it.
    var statusName: String {
        switch self {
        case .up: "connected"
        case .connecting: "connecting"
        case .error: "error"
        }
    }
}
