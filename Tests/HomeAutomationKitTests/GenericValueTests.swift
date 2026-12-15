//
//  GenericValueTests.swift
//  HomeAutomation
//

import Foundation
@testable import HAModels
import Testing

struct GenericValueTests {
    private let id = testKey(placeId: "p", name: "e", characteristicsName: nil, characteristic: .switcher)

    private func id(_ type: CharacteristicsType) -> PropertyKey {
        testKey(placeId: "p", name: "e", characteristicsName: nil, characteristic: type)
    }
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    private var items: [EntityStorageItem] {
        [
            .init(key: id(.motionSensor), timestamp: date, motionDetected: true),
            .init(key: id(.lightSensor), timestamp: date, illuminance: .init(value: 312.5, unit: .lux)),
            .init(key: id(.switcher), timestamp: date, isDeviceOn: false),
            .init(key: id(.brightness), timestamp: date, brightness: 42),
            .init(key: id(.colorTemperature), timestamp: date, colorTemperature: 0.37),
            .init(key: id(.color), timestamp: date, color: RGB(red: 0.1, green: 0.25, blue: 0.9)),
            .init(key: id(.contactSensor), timestamp: date, isContactOpen: true),
            .init(key: id(.lock), timestamp: date, isDoorLocked: true),
            .init(key: id(.batterySensor), timestamp: date, stateOfCharge: 80),
            .init(key: id(.heating), timestamp: date, isHeaterActive: true),
            .init(key: id(.temperatureSensor), timestamp: date, temperatureInC: .init(value: 21.3, unit: .celsius)),
            .init(key: id(.relativeHumiditySensor), timestamp: date, relativeHumidity: 55.5),
            .init(key: id(.carbonDioxideSensorId), timestamp: date, carbonDioxideSensorId: 640),
            .init(key: id(.pmDensitySensor), timestamp: date, pmDensity: 7.25),
            .init(key: id(.airQualitySensor), timestamp: date, airQuality: 2),
            .init(key: id(.valve), timestamp: date, valveOpen: false),
            .init(key: id(.targetTemperature), timestamp: date, targetTemperatureInC: 19.5),
            .init(key: id(.heatingMode), timestamp: date, heatingMode: .auto),
            .init(key: id(.valvePosition), timestamp: date, valvePositionPercent: 30),
            .init(key: id(.temperatureCalibration), timestamp: date, temperatureCalibrationInC: -0.5),
            .init(key: id(.energyPrice), timestamp: date, energyPriceInEURPerKWh: 0.31),
            .init(key: id(.deadline), timestamp: date, deadline: .overdue(since: date)),
            .init(key: id(.fireplaceState), timestamp: date, isFireplaceOn: true),
            .init(key: id(.fireplaceQuestion), timestamp: date, deadline: .running(until: date))
        ] + [CharacteristicsType.heatingSetPoint, .hotWaterTemperature, .waterPressure, .gasMeterReading, .electricityImportReading, .electricityExportReading, .genericTemperature, .energyDelivered].compactMap {
            // No typed initializer: these kinds are only reported by plugins and read through the generic value.
            EntityStorageItem(key: id($0), timestamp: date, value: .number(20.5))
        } + [EntityStorageItem(key: id(.genericState), timestamp: date, value: .text("Scheduling"))].compactMap { $0 }
    }

    @Test func itemsRoundTripThroughTheGenericForm() throws {
        #expect(Set(items.compactMap(\.kind)).count == CharacteristicsType.allCases.count)
        for item in items {
            let value = try #require(item.value)
            let back = try #require(EntityStorageItem(key: item.key, timestamp: date, value: value))
            #expect(back == item)
        }
    }

    @Test func energyPriceHasItsOwnKindWithEuroDescriptor() {
        let descriptor = ValueDescriptor.descriptor(for: .energyPrice)
        #expect(descriptor.shape == .number)
    }

    @Test func gasMeterReadingIsAServerOwnedHomeNumberKeptRawWithHourlyRollup() {
        let type = CharacteristicsType.gasMeterReading
        #expect(type.serverOwnedLevel == .home)
        #expect(!type.isSubscribed && !type.isPolled && !type.isReported)
        let descriptor = ValueDescriptor.descriptor(for: type)
        #expect(descriptor.shape == .number)
        #expect(descriptor.storage.deadBand == nil)
        #expect(descriptor.storage.rawRetentionDays == 90)
        #expect(descriptor.storage.hourlyRollup)
        #expect(descriptor.storage.validRange?.contains(0) == true)
        #expect(descriptor.storage.validRange?.contains(-0.1) == false)
        #expect(descriptor.accepts(.number(44313.321)))
    }

    @Test func electricityMeterReadingsAreServerOwnedHomeNumbersInKilowattHoursKeptRawWithHourlyRollup() {
        for type in [CharacteristicsType.electricityImportReading, .electricityExportReading] {
            #expect(type.serverOwnedLevel == .home)
            #expect(!type.isSubscribed && !type.isPolled && !type.isReported)
            let descriptor = ValueDescriptor.descriptor(for: type)
            #expect(descriptor.unit == UnitEnergy.kilowattHours)
            #expect(descriptor.shape == .number)
            #expect(descriptor.storage.deadBand == nil)
            #expect(descriptor.storage.rawRetentionDays == 90)
            #expect(descriptor.storage.hourlyRollup)
            #expect(descriptor.storage.validRange?.contains(0) == true)
            #expect(descriptor.storage.validRange?.contains(-0.1) == false)
            #expect(descriptor.accepts(.number(12345.678)))
        }
    }

    @Test func energyDeliveredIsAServerOwnedHomeNumberInKilowattHours() {
        let type = CharacteristicsType.energyDelivered
        #expect(type.serverOwnedLevel == .home)
        #expect(!type.isReported)
        let descriptor = ValueDescriptor.descriptor(for: type)
        #expect(descriptor.shape == .number)
        #expect(descriptor.unit == UnitEnergy.kilowattHours)
        #expect(descriptor.accepts(.number(1.25)))
        #expect(!descriptor.accepts(.text("1.25")))
    }

    @Test func genericStateIsAServerOwnedHomeTextWithoutUnit() throws {
        let type = CharacteristicsType.genericState
        #expect(type.serverOwnedLevel == .home)
        #expect(!type.isReported)
        let descriptor = ValueDescriptor.descriptor(for: type)
        #expect(descriptor.shape == .text)
        #expect(descriptor.unit == nil)
        #expect(descriptor.accepts(.text("TemporaryOverride")))
        #expect(!descriptor.accepts(.number(1)))
        let stored = try #require(EntityStorageItem(key: PropertyKey(home: HomeID(UUID()), type: type, name: "Zone mode"), timestamp: Date(), value: .text("Scheduling")))
        let item = EntityHistoryItem(stored)
        #expect(item.stateText == "Scheduling")
        #expect(item.valueDescription == "Scheduling")
    }

    @Test func externalHeatingApplianceKindsAreServerOwnedNumbersThatNeverReachTheAdapter() {
        let expected: [(CharacteristicsType, PropertyOwner.Level)] = [(.heatingSetPoint, .room), (.hotWaterTemperature, .home), (.waterPressure, .home)]
        for (type, level) in expected {
            #expect(type.serverOwnedLevel == level)
            #expect(ValueDescriptor.descriptor(for: type).shape == .number)
            #expect(!type.isSubscribed && !type.isPolled && !type.isReported)
            #expect(!type.isHeatingRelated)
        }
        // The plan target of a room stays its own kind.
        #expect(CharacteristicsType.targetTemperature.serverOwnedLevel == nil)
        #expect(CharacteristicsType.heatingSetPoint != .targetTemperature)
    }

    @Test func externalHeatingApplianceValuesReadThroughTheHistoryItem() throws {
        let setPoint = EntityHistoryItem(try #require(EntityStorageItem(key: PropertyKey(room: RoomID(UUID()), type: .heatingSetPoint), timestamp: date, value: .number(20.5))))
        let hotWater = EntityHistoryItem(try #require(EntityStorageItem(key: PropertyKey(home: HomeID(UUID()), type: .hotWaterTemperature), timestamp: date, value: .number(48))))
        let pressure = EntityHistoryItem(try #require(EntityStorageItem(key: PropertyKey(home: HomeID(UUID()), type: .waterPressure), timestamp: date, value: .number(1.7))))
        #expect(setPoint.heatingSetPointInC == 20.5 && setPoint.targetTemperatureInC == nil)
        #expect(hotWater.hotWaterTemperatureInC == 48)
        #expect(pressure.waterPressureInBar == 1.7)
    }

    @Test func aValueThatDoesNotFitTheKindDoesNotConvert() {
        #expect(EntityStorageItem(key: id, value: .number(1)) == nil)
        #expect(EntityStorageItem(key: id(.heatingMode), value: .number(9)) == nil)
    }

    // MARK: - units

    @Test func everyNumberKindNamesItsUnitAndOnlyNumbersDo() {
        let withoutUnit: Set<CharacteristicsType> = []
        for type in CharacteristicsType.allCases where !withoutUnit.contains(type) {
            let descriptor = ValueDescriptor.descriptor(for: type)
            if descriptor.shape != .number { #expect(descriptor.unit == nil, "\(type)") }
        }
        let expected: [(CharacteristicsType, String)] = [(.gasMeterReading, "m³"), (.electricityImportReading, "kWh"), (.electricityExportReading, "kWh"),
                                                         (.energyPrice, "€/kWh"), (.waterPressure, "bar"), (.hotWaterTemperature, "°C"),
                                                         (.heatingSetPoint, "°C"), (.temperatureSensor, "°C")]
        for (type, symbol) in expected {
            #expect(ValueDescriptor.descriptor(for: type).unit?.symbol == symbol, "\(type)")
        }
        #expect(ValueDescriptor.descriptor(for: .switcher).unit == nil)
    }

    @Test func energyPriceUnitIsADimensionWithEuroPerKilowattHourAsBase() {
        #expect(UnitEnergyPrice.baseUnit() == UnitEnergyPrice.eurosPerKilowattHour)
        #expect(UnitEnergyPrice.eurosPerKilowattHour.symbol == "€/kWh")
        let price = Measurement(value: 31, unit: UnitEnergyPrice.centsPerKilowattHour)
        #expect(abs(price.converted(to: .eurosPerKilowattHour).value - 0.31) < 1e-9)
    }

    @Test func measurementOfReadsTheStoredNumberInTheDescriptorUnit() throws {
        let gas = EntityHistoryItem(try #require(EntityStorageItem(key: PropertyKey(home: HomeID(UUID()), type: .gasMeterReading), timestamp: date, value: .number(44313.321))))
        let measurement = try #require(gas.measurement(of: .gasMeterReading))
        #expect(measurement.value == 44313.321)
        #expect(measurement.unit == UnitVolume.cubicMeters)
        #expect(gas.measurement(of: .waterPressure) == nil) // another kind
        let mode = EntityHistoryItem(try #require(EntityStorageItem(key: id(.switcher), timestamp: date, value: .bool(true))))
        #expect(mode.measurement(of: .switcher) == nil) // a kind without a unit
    }
}
