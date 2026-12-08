//
//  EntityStorageDbRepository+Functions.swift
//  HomeAutomationServer
//

import Fluent
import Foundation
import HAModels
import SQLKit

extension EntityStorageDbRepository: FunctionReadStore {
    func currentProperties() async throws -> [FunctionProperty] {
        let entities = try await EntityDbItem.query(on: database()).filter(\.$functionId != nil).all()
        guard !entities.isEmpty else { return [] }
        var current: [PropertyKey: EntityStorageItem] = [:]
        for item in try await getAllCurrent() { current[item.key] = item }
        return entities.compactMap { entity in
            guard let functionId = entity.functionId, let key = entity.key else { return nil }
            guard let item = current[key] else { return nil }
            return FunctionProperty(functionId: functionId,
                                    characteristicType: entity.characteristicType,
                                    value: item.value,
                                    timestamp: item.timestamp,
                                    lastReport: item.lastReport)
        }
    }
}
