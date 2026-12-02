//
//  HistoryMoveCommand.swift
//  HomeAutomationServer
//

import Foundation
import Vapor

/// Runs the move: reads, plans, and with `apply` writes. Separate from the command so a test drives it without a console.
struct HistoryMoveRunner: Sendable {
    let store: HistoryMoveStore
    let directory: any DeviceDirectoryStore

    struct Outcome: Sendable {
        var plan: HistoryMovePlan
        var report: HistoryMoveReport
        var moved: Int
    }

    /// - Parameters:
    ///   - confirmed: entity id to function id of the matches by name that Julian confirmed.
    ///   - apply: `false` is the dry run and writes nothing.
    func run(apply: Bool, confirmed: [UUID: UUID] = [:], options: HistoryMoveOptions = HistoryMoveOptions()) async throws -> Outcome {
        try await store.requireColumns()
        let plan = HistoryMovePlanner.plan(entities: try await store.entitiesToMove(),
                                           inventory: try await store.inventory(),
                                           directory: try await directory.snapshot(),
                                           options: options,
                                           confirmed: confirmed)
        let moved = apply ? try await store.apply(plan) : 0
        return Outcome(plan: plan, report: HistoryMoveReport(plan), moved: moved)
    }
}

/// `migrate-history`: the move of the stored histories onto the house model (migration plan, section "Ticket 003").
/// Without `--apply` it is the dry run: it prints the lists for Julian, writes the report and changes nothing.
struct HistoryMoveCommand: AsyncCommand {
    static let name = "migrate-history"

    struct Signature: CommandSignature {
        @Flag(name: "apply", help: "Write the move. Without it nothing is written (dry run).")
        var apply: Bool

        @Option(name: "report", help: "Where the report (JSON) is written; default history-move-report.json.")
        var report: String?

        @Option(name: "confirmed", help: "The report of the dry run, reduced to the matches by name that are confirmed.")
        var confirmed: String?

        @Option(name: "home", help: "The home of the server-owned values (outdoor temperature, electricity price) when there are several.")
        var home: String?

        @Option(name: "fireplace-room", help: "The room the fireplace stands in.")
        var fireplaceRoom: String?

        init() {}
    }

    var help: String {
        "Moves the stored histories onto the functions of the device directory. Dry run by default; --apply writes."
    }

    func run(using context: CommandContext, signature: Signature) async throws {
        let app = context.application
        let runner = HistoryMoveRunner(store: HistoryMoveStore(database: { app.db }), directory: app.deviceDirectory)
        var confirmed: [UUID: UUID] = [:]
        if let path = signature.confirmed {
            confirmed = try HistoryMoveReport.confirmations(in: try Data(contentsOf: URL(fileURLWithPath: path)))
        }
        let outcome = try await runner.run(apply: signature.apply,
                                           confirmed: confirmed,
                                           options: HistoryMoveOptions(homeName: signature.home, fireplaceRoom: signature.fireplaceRoom))
        let path = signature.report ?? "history-move-report.json"
        try outcome.report.json().write(to: URL(fileURLWithPath: path))
        context.console.print(outcome.report.text())
        if !outcome.plan.rejectedConfirmations.isEmpty {
            context.console.print("\nBestätigungen ohne passenden Vorschlag (übersprungen): \(outcome.plan.rejectedConfirmations.map(\.uuidString).joined(separator: ", "))")
        }
        context.console.print(signature.apply
            ? "\nAngewendet: \(outcome.moved) Entities zugeordnet. Bericht: \(path)"
            : "\nProbelauf, nichts geschrieben. Bericht: \(path)")
    }
}
