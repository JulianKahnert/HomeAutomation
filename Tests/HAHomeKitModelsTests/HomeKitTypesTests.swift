import Foundation
@testable import HAHomeKitModels
import Testing

struct HomeKitTypesTests {
    @Test func theGeneratedTableHoldsAppleUUIDsAsRawValues() {
        // known values of the HAP specification, written down independently of the generator
        #expect(HomeKitCharacteristicType.currentTemperature.rawValue == "00000011-0000-1000-8000-0026BB765291")
        #expect(HomeKitCharacteristicType.pm2_5Density.rawValue == "000000C6-0000-1000-8000-0026BB765291")
        #expect(HomeKitServiceType.thermostat.rawValue == "0000004A-0000-1000-8000-0026BB765291")
        #expect(HomeKitServiceType.heaterCooler.rawValue == "000000BC-0000-1000-8000-0026BB765291")
    }

    @Test func theTableIsCompleteAndUnique() {
        let all = HomeKitCharacteristicType.allCases.map(\.rawValue) + HomeKitServiceType.allCases.map(\.rawValue)
        #expect(all.count >= 150)
        #expect(Set(HomeKitCharacteristicType.allCases.map(\.rawValue)).count == HomeKitCharacteristicType.allCases.count)
        #expect(Set(HomeKitServiceType.allCases.map(\.rawValue)).count == HomeKitServiceType.allCases.count)
        #expect(all.allSatisfy { $0.hasSuffix("-0000-1000-8000-0026BB765291") })
    }

    @Test func theVendorTableIsSeparateFromApplesTypes() {
        #expect(HomeKitCharacteristicType(rawValue: HomeKitVendorCharacteristicType.eveValvePosition.rawValue) == nil)
    }

    @Test func aRawReportSurvivesTheWireWithAnUnknownType() throws {
        let report = RawReport(address: HomeKitAddress(accessory: "a", service: "s", characteristic: "c"),
                               type: "FFFFFFFF-0000-0000-0000-000000000000",
                               value: .data(Data([1, 2])),
                               timestamp: Date(timeIntervalSince1970: 5))
        let decoded = try JSONDecoder().decode(RawReport.self, from: JSONEncoder().encode(report))
        #expect(decoded == report)
    }

    @Test func aRawValueReadsAsTheShapeHomeKitUsed() {
        #expect(RawValue.double(3).integer == 3)
        #expect(RawValue.double(3.5).integer == nil)
        #expect(RawValue.int(1).boolean == true)
        #expect(RawValue.int(2).boolean == nil)
        #expect(RawValue.bool(true).number == nil)
    }
}
