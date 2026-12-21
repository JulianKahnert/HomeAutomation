//
//  EnergyDashboard.swift
//  HAModels
//

import Foundation

/// The names of the home's measuring points that a server plugin reports and the dashboard reads. Both sides use these
/// constants, so a renamed point cannot split them.
public enum EnergyMeasuringPoint {
    /// The car at the wallbox: `genericState` holds a ``CarChargingState``, `energyDelivered` the energy per period.
    public static let carCharging = "Auto laden"
    /// The energy of the solar panels per period (`energyDelivered`).
    public static let solarProduction = "PV-Erzeugung"
}

/// What the car does at the wallbox; stored as the text of a `genericState`.
public enum CarChargingState: String, Sendable, Codable, CaseIterable {
    case charging
    case connected
    case disconnected
}

/// The consumption of a meter in one calendar period (a day or a month of the home's time zone).
public struct ConsumptionBucket: Sendable, Equatable, Identifiable {
    /// Start of the period.
    public let start: Date
    /// `nil` when the readings do not cover the period.
    public let amount: Double?
    /// The readings cover only a part of the period, e.g. the running month.
    public let isPartial: Bool

    public var id: Date { start }

    public init(start: Date, amount: Double?, isPartial: Bool = false) {
        self.start = start
        self.amount = amount
        self.isPartial = isPartial
    }
}

/// The energy and heat pump part of the dashboard, built by the app from the server's generic reads only.
public struct EnergyDashboard: Sendable, Equatable {
    /// One current value with the name of its measuring point; `name` is `nil` for a property without one.
    public struct Measurement: Sendable, Equatable, Identifiable {
        public let key: PropertyKey
        public let value: Double
        public let timestamp: Date

        public var id: PropertyKey { key }
        public var name: String? { key.name }

        public init(key: PropertyKey, value: Double, timestamp: Date) {
            self.key = key
            self.value = value
            self.timestamp = timestamp
        }
    }

    /// The car at the wallbox; the dashboard has none while no plugin reports it.
    public struct Car: Sendable, Equatable {
        public let state: CarChargingState
        public let since: Date
        /// kWh charged since midnight; `nil` without a report.
        public let energyToday: Double?
        /// When the car charged in the last seven days, oldest first; a running charge ends now.
        public let charges: [DateInterval]

        public init(state: CarChargingState, since: Date, energyToday: Double?, charges: [DateInterval]) {
            self.state = state
            self.since = since
            self.energyToday = energyToday
            self.charges = charges
        }
    }

    public var outdoorTemperature: Double?
    /// The named temperatures, the hot water temperature and the water pressure, without the outdoor temperatures.
    public var heatPump: [Measurement]
    /// EUR/kWh of the running price slot.
    public var currentPrice: Double?
    /// kWh taken from the grid since midnight.
    public var electricityToday: Double?
    /// EUR for ``electricityToday``, each stretch at its price of the time; `nil` when a price is missing.
    public var costToday: Double?
    /// The last seven days, today last, in kWh.
    public var electricityDays: [ConsumptionBucket]
    /// All months from January of last year to the running month, in kWh.
    public var electricityMonths: [ConsumptionBucket]
    /// Like ``electricityMonths``, in m³.
    public var gasMonths: [ConsumptionBucket]
    /// kWh of the solar panels since midnight; `nil` while no plugin reports it.
    public var solarToday: Double?
    public var car: Car?
    /// The time zone the periods were cut in.
    public var timeZone: TimeZone

    public init(outdoorTemperature: Double? = nil,
                heatPump: [Measurement] = [],
                currentPrice: Double? = nil,
                electricityToday: Double? = nil,
                costToday: Double? = nil,
                electricityDays: [ConsumptionBucket] = [],
                electricityMonths: [ConsumptionBucket] = [],
                gasMonths: [ConsumptionBucket] = [],
                solarToday: Double? = nil,
                car: Car? = nil,
                timeZone: TimeZone = HeatingRoomSources.defaultTimeZone) {
        self.outdoorTemperature = outdoorTemperature
        self.heatPump = heatPump
        self.currentPrice = currentPrice
        self.electricityToday = electricityToday
        self.costToday = costToday
        self.electricityDays = electricityDays
        self.electricityMonths = electricityMonths
        self.gasMonths = gasMonths
        self.solarToday = solarToday
        self.car = car
        self.timeZone = timeZone
    }
}
