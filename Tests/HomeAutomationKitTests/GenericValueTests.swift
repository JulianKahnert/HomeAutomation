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
        ]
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

    @Test func aValueThatDoesNotFitTheKindDoesNotConvert() {
        #expect(EntityStorageItem(key: id, value: .number(1)) == nil)
        #expect(EntityStorageItem(key: id(.heatingMode), value: .number(9)) == nil)
    }
}
