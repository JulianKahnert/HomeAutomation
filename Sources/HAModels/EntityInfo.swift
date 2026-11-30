//
//  EntityInfo.swift
//  HAModels
//
//  Created for entity history visualization feature
//

import Foundation

/// A property with the name the app shows for it (the server sends keys, no names).
public struct EntityInfo: Identifiable, Sendable, Codable, Equatable, Hashable {
    public let key: PropertyKey
    /// What the screen is called, for example "Eve Motion (Arbeitszimmer)".
    public let title: String

    public var id: String { key.description }

    public init(key: PropertyKey, title: String) {
        self.key = key
        self.title = title
    }

    #if DEBUG
    /// Creates a placeholder entity for preview/testing
    public static func preview(title: String = "Light (Living room)", type: CharacteristicsType = .switcher) -> EntityInfo {
        EntityInfo(key: PropertyKey(function: FunctionID(), type: type), title: title)
    }
    #endif
}
