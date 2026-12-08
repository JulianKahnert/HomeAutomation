//
//  InventoryImportCommand.swift
//  HomeAutomationServer
//

import Foundation
import HAHomeKitModels
import HAModels
import Vapor

/// `import-inventory --file <file>` or `import-inventory --from-table`: reads the inventory JSON the server writes with `HA_INVENTORY_DUMP_PATH` and stores it
/// like an adapter handshake does (same `InventoryStorage`), so a copy of the production data gets its inventory and
/// device directory without an adapter. `--from-table` takes the inventory from the table of the database it runs
/// against (a copy of the old production server's, which writes no JSON) and leaves the table untouched. Needed for the dry run of `migrate-history`.
struct InventoryImportCommand: AsyncCommand {
    static let name = "import-inventory"

    struct Signature: CommandSignature {
        @Option(name: "file", help: "The inventory JSON written by a server with HA_INVENTORY_DUMP_PATH. Not with --from-table.")
        var file: String?

        @Flag(name: "from-table", help: "Read the inventory from the homekitInventory table of the database this runs against.")
        var fromTable: Bool

        init() {}
    }

    var help: String {
        "Stores an inventory JSON file (HA_INVENTORY_DUMP_PATH) and builds the device directory from it, like an adapter handshake."
    }

    static func load(_ path: String) throws -> HomeKitInventory {
        try JSONDecoder().decode(HomeKitInventory.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    }

    /// The whole import; the command only prints what it returns.
    static func importFile(_ path: String, into app: Application) async throws -> HomeKitInventory {
        let inventory = try load(path)
        let repository = app.homekitInventoryRepository
        let storage = InventoryStorage(replace: { try await repository.replace(with: $0, syncedAt: $1) },
                                       directory: app.deviceDirectory,
                                       dumpPath: nil,
                                       logger: app.logger)
        try await storage.store(inventory, at: Date())
        return inventory
    }

    /// Builds the inventory from the table and syncs only the directory with it, at the time of the snapshot (`syncedAt`).
    /// The table is not rewritten: its rows would be rebuilt from the model, and `syncedAt` would turn from the age of
    /// the data into the time of the import. The age stays visible, and the directory's placements start when the data is from.
    static func importTable(into app: Application) async throws -> (inventory: HomeKitInventory, syncedAt: Date)? {
        guard let (inventory, syncedAt) = try await InventoryFromTable.load(from: app.db) else { return nil }
        let storage = InventoryStorage(replace: { _, _ in }, directory: app.deviceDirectory, dumpPath: nil, logger: app.logger)
        try await storage.store(inventory, at: syncedAt)
        return (inventory, syncedAt)
    }

    func run(using context: CommandContext, signature: Signature) async throws {
        if signature.fromTable {
            guard let (inventory, syncedAt) = try await Self.importTable(into: context.application) else {
                throw Abort(.badRequest, reason: "Die Tabelle homekitInventory ist leer.")
            }
            let age = Int(Date().timeIntervalSince(syncedAt) / 86400)
            context.console.print("Verzeichnis aus der Tabelle abgeglichen (Bestand von \(syncedAt), \(age) Tage alt): \(inventory.summary)")
            return
        }
        guard let file = signature.file else { throw Abort(.badRequest, reason: "Entweder --file oder --from-table angeben.") }
        let inventory = try await Self.importFile(file, into: context.application)
        context.console.print("Bestand gespeichert und Verzeichnis abgeglichen: \(inventory.summary)")
    }
}
