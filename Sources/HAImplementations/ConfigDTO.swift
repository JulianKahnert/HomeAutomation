//
//  ConfigDTO.swift
//  HomeAutomationServer
//
//  Created by Julian Kahnert on 14.02.25.
//

import HAModels

public struct ConfigDTO: Codable, Sendable {
    /// The location of the homes the configuration names (glossary: Zuhause); a home without an entry has no location.
    public let homes: [HomeLocation]
    public let automations: [AnyAutomation]

    public init(homes: [HomeLocation] = [], automations: [AnyAutomation]) {
        self.homes = homes
        self.automations = automations
    }

    private enum CodingKeys: String, CodingKey {
        case homes, automations
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // A config stored before the homes had a location of their own (it has a single `location` instead) names none.
        homes = try container.decodeIfPresent([HomeLocation].self, forKey: .homes) ?? []
        automations = try container.decode([AnyAutomation].self, forKey: .automations)
    }
}
