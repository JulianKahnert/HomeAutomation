//
//  OpenAPIController+Devices.swift
//  HomeAutomationServer
//

import Foundation
import HAModels
import Vapor

extension OpenAPIController {
    func getDevices(_ input: Operations.GetDevices.Input) async throws -> Operations.GetDevices.Output {
        let devices = try await request.application.deviceCatalog.devices()
        return .ok(.init(body: .json(devices.map(Components.Schemas.DeviceListItem.init))))
    }

    func getDevice(_ input: Operations.GetDevice.Input) async throws -> Operations.GetDevice.Output {
        let deviceId = try Self.id(input.path.deviceId, named: "device")
        guard let detail = try await request.application.deviceCatalog.detail(of: deviceId) else {
            return .notFound(.init())
        }
        return .ok(.init(body: .json(.init(detail))))
    }

    /// A path id that is no UUID is a bad request, not another id.
    static func id(_ text: String, named name: String) throws -> UUID {
        guard let id = UUID(uuidString: text) else { throw Abort(.badRequest, reason: "Invalid \(name) id: \(text)") }
        return id
    }

    func getFunctionHistory(_ input: Operations.GetFunctionHistory.Input) async throws -> Operations.GetFunctionHistory.Output {
        guard let type = CharacteristicsType(rawValue: input.query.characteristicType) else {
            throw Abort(.badRequest, reason: "Invalid characteristic type: \(input.query.characteristicType)")
        }
        let functionId = try Self.id(input.path.functionId, named: "function")
        let limit = Self.clampedLimit(input.query.limit)
        let startDate = input.query.startDate
        let cursor = input.query.cursor
        let until = [input.query.endDate, cursor].compactMap { $0 }.min()
        let page = try await request.application.deviceCatalog.store.history(ofFunction: functionId,
                                                                             characteristicType: type,
                                                                              from: startDate,
                                                                              until: until,
                                                                              limit: limit,
                                                                              includePrevious: input.query.includePrevious ?? false)
        let shown = page.items
        let isLastPage = !page.hasMore
        let schemaItems = shown.map { reading in
            Components.Schemas.EntityHistoryItem(valueKind: type.rawValue,
                                                 value: reading.value(of: type).map { .init($0) },
                                                 timestamp: reading.timestamp)
        }
        let next = isLastPage ? nil : Self.nextHistoryCursor(lastTimestamp: schemaItems.last?.timestamp, startDate: startDate)
        return .ok(.init(body: .json(.init(items: schemaItems, nextCursor: next))))
    }
}

extension Components.Schemas.DeviceListItem {
    init(_ item: DeviceListItem) {
        self.init(id: item.id.uuidString,
                  name: item.name,
                  category: item.category,
                  functionKinds: item.functionKinds,
                  homeId: item.homeId.uuidString,
                  homeName: item.homeName,
                  roomId: item.roomId?.uuidString,
                  roomName: item.roomName,
                  zoneNames: item.zoneNames,
                  hasBattery: item.hasBattery,
                  batteryLevel: item.batteryLevel,
                  isReachable: item.isReachable,
                  lastSeen: item.lastSeen)
    }
}

extension Components.Schemas.DeviceDetail {
    init(_ detail: DeviceDetail) {
        self.init(device: .init(detail.device),
                  properties: detail.properties.map {
                      .init(functionId: $0.functionId.uuidString,
                            functionName: $0.functionName,
                            functionKind: $0.functionKind,
                            valueKind: $0.valueKind,
                            value: $0.value.map { .init($0) },
                            timestamp: $0.timestamp)
                  },
                  placements: detail.placements.map { .init(roomId: $0.roomId.uuidString, roomName: $0.roomName, from: $0.from, until: $0.until) })
    }
}
