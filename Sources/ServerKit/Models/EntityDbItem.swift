//
//  EntityDbItem.swift
//  HomeAutomationServer
//

import Fluent
import Foundation
import HAModels

/// The directory of properties: one row per level (a function, a room or a home) and characteristic type. The changes of
/// a property reference it, so a change row carries no names. The level is one of three columns, exactly one set;
/// `ownerId` is generated from them and carries the unique key with the characteristic type.
final class EntityDbItem: Model, @unchecked Sendable {
    static let schema = "entities"

    @ID(key: .id)
    var id: UUID?

    @Field(key: "characteristicType")
    var characteristicType: String

    /// When the property last reported, an unchanged report included: written with each change and otherwise at most
    /// every five minutes. `nil` for a property that has not reported since this column exists.
    @OptionalField(key: "lastReport")
    var lastReport: Date?

    /// The level the history hangs on (ADR-011), exactly one of the three: a function of a device, a room or a home.
    @OptionalField(key: "functionId")
    var functionId: UUID?

    @OptionalField(key: "roomId")
    var roomId: UUID?

    @OptionalField(key: "homeId")
    var homeId: UUID?

    /// The name of a measuring point (ADR-014); `nil` for every other property. Part of the unique key through the generated
    /// column `nameKey`, which the model never writes.
    @OptionalField(key: "name")
    var name: String?

    init() { }

    init(key: PropertyKey) {
        self.characteristicType = key.type.rawValue
        self.name = key.name
        self.lastReport = nil
        switch key.owner {
        case .function(let id): functionId = id.raw
        case .room(let id): roomId = id.raw
        case .home(let id): homeId = id.raw
        }
    }

    /// The key of the property; `nil` for a row of a type this server version does not know.
    var key: PropertyKey? {
        guard let type = CharacteristicsType(rawValue: characteristicType) else { return nil }
        if let functionId { return PropertyKey(owner: .function(FunctionID(functionId)), type: type, name: name) }
        if let roomId { return PropertyKey(room: RoomID(roomId), type: type, name: name) }
        if let homeId { return PropertyKey(home: HomeID(homeId), type: type, name: name) }
        return nil
    }
}

/// One change of one entity: a number or a text, plus where it came from. A Bool is stored as 1 or 0.
final class EntityChangeDbItem: Model, @unchecked Sendable {
    static let schema = "entityChanges"

    /// A database-generated BIGINT: rows append at the end of the clustered index, and equal timestamps order by write.
    @ID(custom: .id, generatedBy: .database)
    var id: Int?

    @Parent(key: "entityId")
    var entity: EntityDbItem

    @Field(key: "timestamp")
    var timestamp: Date

    @Field(key: "number")
    var number: Double?

    @Field(key: "text")
    var text: String?

    @Field(key: "origin")
    var origin: String

    /// The width of the `text` column.
    static let textLimit = 255

    init() { }

    /// - Parameter shape: The shape of the kind's descriptor; only `textWithNumber` (a deadline) splits its text.
    init(entityId: UUID, timestamp: Date, value: Value, shape: ValueDescriptor.Shape = .text, origin: String) {
        self.$entity.id = entityId
        self.timestamp = timestamp
        self.origin = origin
        self.number = nil
        self.text = nil
        switch value {
        case .bool(let flag): number = flag ? 1 : 0
        case .number(let double): number = double
        case .text(let string):
            // A deadline keeps its case in the text and its end in the number, in one row.
            if shape == .textWithNumber, let deadline = Deadline(text: string) {
                text = deadline.caseName
                number = deadline.end?.timeIntervalSince1970
            } else {
                text = string.fitted(toScalars: Self.textLimit)
            }
        }
    }

    /// The value in the shape of the kind's descriptor, `nil` when the column of that shape is empty.
    func value(shape: ValueDescriptor.Shape) -> Value? {
        switch shape {
        case .bool:
            return number.map { .bool($0 != 0) }
        case .number:
            return number.map { .number($0) }
        case .text:
            return text.map { .text($0) }
        case .textWithNumber:
            return text.flatMap { Deadline(caseName: $0, end: number) }.map { .text($0.text) }
        }
    }
}

extension EntityStorageItem {
    /// The typed form of a stored change. A value the typed form cannot hold (a future HAP heating mode)
    /// leaves the item without a value instead of failing the row. `nil` for an entity without a level or of an unknown type.
    /// - Parameter withLastReport: Whether the item carries the entity's time of the last report: the later of
    ///   `entities.lastReport` and the change's own timestamp. That time belongs to the newest change only, so only the
    ///   readers of the current state set it.
    init?(entity: EntityDbItem, change: EntityChangeDbItem, withLastReport: Bool = false) {
        guard let key = entity.key else { return nil }
        let origin = Origin(rawValue: change.origin)
        let shape = ValueDescriptor.descriptor(for: key.type).shape
        // The stored time of the last report is throttled, so a newer change counts through its own timestamp.
        let lastReport = withLastReport ? max(entity.lastReport ?? change.timestamp, change.timestamp) : nil
        if let value = change.value(shape: shape), let item = EntityStorageItem(key: key, timestamp: change.timestamp, value: value, origin: origin) {
            self = item
        } else {
            self = EntityStorageItem(key: key, timestamp: change.timestamp, origin: origin)
        }
        self.lastReport = lastReport
    }
}
