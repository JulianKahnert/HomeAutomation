//
//  Duration.swift
//  
//
//  Created by Julian Kahnert on 08.07.24.
//

import Foundation

public extension Duration {
    var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return Double(seconds) + Double(attoseconds) / 1e18
    }

    static func minutes<T>(_ minutes: T) -> Duration where T: BinaryInteger {
        return .seconds(minutes * 60)
    }
    static func minutes(_ minutes: Double) -> Duration {
        return .seconds(minutes * 60.0)
    }
    static func hours<T>(_ hours: T) -> Duration where T: BinaryInteger {
        return .minutes(hours * 60)
    }
    static func hours(_ hours: Double) -> Duration {
        return .minutes(hours * 60.0)
    }
    static func days<T>(_ days: T) -> Duration where T: BinaryInteger {
        return .hours(days * 24)
    }
    static func days(_ days: Double) -> Duration {
        return .hours(days * 24.0)
    }
}
