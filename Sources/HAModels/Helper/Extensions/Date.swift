//
//  Date.swift
//  HomeAutomationKit
//
//  Created by Julian Kahnert on 03.08.24.
//

import Foundation

public extension Date {
    func percentageOfDay(in timeZone: TimeZone = .current) -> Double {
        var calendar = Calendar.current
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.hour, .minute, .second], from: self)
        guard let hour = components.hour, let minute = components.minute, let second = components.second else {
            preconditionFailure("No time of day in \(components)")
        }
        let totalSeconds = Double(hour * 3600 + minute * 60 + second)
        return totalSeconds / 86400
    }

    func tomorrow() -> Date {
        guard let date = Calendar.current.date(byAdding: DateComponents(day: 1), to: self) else {
            preconditionFailure("No day after \(self)")
        }
        return date
    }

    func fourDaysAgo() -> Date {
        guard let date = Calendar.current.date(byAdding: DateComponents(day: -4), to: self) else {
            preconditionFailure("No day four days before \(self)")
        }
        return date
    }
}
