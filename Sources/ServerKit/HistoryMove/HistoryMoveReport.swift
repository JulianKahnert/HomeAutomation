//
//  HistoryMoveReport.swift
//  HomeAutomationServer
//

import Foundation

/// What the dry run gives Julian, as JSON and as text. The JSON is also the confirmation: the entries left in `nameOnly`
/// are the matches by name he confirms, and the real run reads the file back.
struct HistoryMoveReport: Codable, Equatable {
    struct Entity: Codable, Equatable {
        var entityId: UUID
        var placeId: String
        var name: String
        var characteristicsName: String?
        var characteristicType: String
        var changes: Int
        var firstChange: Date?
        var lastChange: Date?

        init(_ entity: MoveEntity) {
            entityId = entity.id
            placeId = entity.placeId
            name = entity.name
            characteristicsName = entity.characteristicsName
            characteristicType = entity.characteristicType
            changes = entity.changeCount
            firstChange = entity.firstChange
            lastChange = entity.lastChange
        }
    }

    struct NameOnly: Codable, Equatable {
        var entity: Entity
        /// The function the name points to; a confirmation counts only while it is still the one the planner proposes.
        var functionId: UUID
        var device: String
        var function: String
        var deviceRoom: String?
    }

    struct Orphan: Codable, Equatable {
        var entity: Entity
        var reason: String
    }

    /// A function without a device that took the history of a service HomeKit no longer shows.
    struct OrphanedFunction: Codable, Equatable {
        var functionId: UUID
        var name: String
        var entities: [Entity]
    }

    struct Mixed: Codable, Equatable {
        var entity: Entity
        var device: String
        var assignedFunctionId: UUID
        var functions: [String]
    }

    struct Summary: Codable, Equatable {
        var entities: Int
        var direct: Int
        var confirmedByName: Int
        var serverOwned: Int
        var nameOnly: Int
        var orphans: Int
        var orphanedFunctions: Int
        var mixed: Int
        var placementsMovedEarlier: Int
        var placementsInserted: Int
    }

    var summary: Summary
    var nameOnly: [NameOnly]
    var orphans: [Orphan]
    var orphanedFunctions: [OrphanedFunction]
    var mixed: [Mixed]
    var placementNotes: [String]

    init(_ plan: HistoryMovePlan) {
        func count(_ how: HistoryMovePlan.How) -> Int { plan.assignments.filter { $0.how == how }.count }
        nameOnly = plan.proposals.map {
            NameOnly(entity: Entity($0.entity), functionId: $0.functionID, device: $0.deviceName, function: $0.functionName, deviceRoom: $0.deviceRoom)
        }
        orphans = plan.orphans.map { Orphan(entity: Entity($0.entity), reason: $0.reason) }
        orphanedFunctions = plan.orphanedFunctions.map { OrphanedFunction(functionId: $0.function.id, name: $0.function.name, entities: $0.entities.map(Entity.init)) }
        mixed = plan.mixed.map { Mixed(entity: Entity($0.entity), device: $0.deviceName, assignedFunctionId: $0.assignedFunctionID, functions: $0.functionNames) }
        placementNotes = plan.placements.notes
        summary = Summary(entities: plan.assignments.count + plan.proposals.count + plan.orphans.count,
                          direct: count(.direct),
                          confirmedByName: count(.confirmedByName),
                          serverOwned: count(.serverOwned),
                          nameOnly: plan.proposals.count,
                          orphans: plan.orphans.count,
                          orphanedFunctions: plan.orphanedFunctions.count,
                          mixed: plan.mixed.count,
                          placementsMovedEarlier: plan.placements.startMoves.count,
                          placementsInserted: plan.placements.inserts.count)
    }

    func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    /// The confirmation in a file: entity id to the function id of the match by name.
    static func confirmations(in data: Data) throws -> [UUID: UUID] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let report = try decoder.decode(HistoryMoveReport.self, from: data)
        return Dictionary(report.nameOnly.map { ($0.entity.entityId, $0.functionId) }) { first, _ in first }
    }

    /// The two lists Julian needs, then the mixed histories.
    func text() -> String {
        func label(_ entity: Entity) -> String {
            let service = entity.characteristicsName.map { " (\($0))" } ?? ""
            return "\(entity.placeId) / \(entity.name)\(service) [\(entity.characteristicType)], \(entity.changes) Änderungen"
        }
        var lines = [
            "Umzug der Verläufe: \(summary.entities) Entities",
            "  direkt zugeordnet: \(summary.direct), servereigen: \(summary.serverOwned), bestätigt über den Namen: \(summary.confirmedByName)",
            "  nur über den Namen (zur Bestätigung): \(summary.nameOnly), ohne Entscheidung: \(summary.orphans), Funktionen ohne Gerät: \(summary.orphanedFunctions), gemischt: \(summary.mixed)",
            "  Aufstellungen: \(summary.placementsMovedEarlier) früher begonnen, \(summary.placementsInserted) frühere eingefügt",
            "", "Zuordnung nur über den Namen (zur Bestätigung):"
        ]
        lines += nameOnly.isEmpty ? ["  (keine)"] : nameOnly.map { "  \(label($0.entity)) -> \($0.device) / \($0.function), steht jetzt in \($0.deviceRoom ?? "?")" }
        lines += ["", "Ohne Entscheidung (bleiben unverändert liegen, nichts wird gelöscht):"]
        lines += orphans.isEmpty ? ["  (keine)"] : orphans.map { "  \(label($0.entity)): \($0.reason)" }
        lines += ["", "Verwaist, an eine Funktion ohne Gerät gehängt (Verlauf bleibt lesbar):"]
        lines += orphanedFunctions.isEmpty ? ["  (keine)"] : orphanedFunctions.flatMap { function in function.entities.map { "  \(label($0))" } }
        lines += ["", "Gemischte Verläufe (mehrere gleichartige Services in einer Zeile, einer Funktion zugeordnet):"]
        lines += mixed.isEmpty ? ["  (keine)"] : mixed.map { "  \(label($0.entity)) -> \($0.device): \($0.functions.joined(separator: ", "))" }
        if !placementNotes.isEmpty {
            lines += ["", "Hinweise zu Aufstellungen:"] + placementNotes.map { "  \($0)" }
        }
        return lines.joined(separator: "\n")
    }
}
