//
//  RawValuePacking.swift
//  Adapter
//

#if canImport(HomeKit)
import Foundation
import HAHomeKitModels

/// Packing is the only translation the adapter does: what HomeKit holds goes into a `RawValue` and back, nothing
/// is interpreted.
extension RawValue {
    /// Packs the value of a characteristic; `nil` for no value and for kinds the link does not carry.
    init?(homeKitValue value: Any?) {
        switch value {
        case nil:
            return nil
        case let number as NSNumber:
            // Only a real CFBoolean is a bool: `NSNumber(value: 1)` also answers `objCType == "c"` for an Int8.
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else if CFNumberIsFloatType(number) {
                self = .double(number.doubleValue)
            } else {
                self = .int(number.int64Value)
            }
        case let text as String:
            self = .string(text)
        case let data as Data:
            self = .data(data)
        default:
            return nil
        }
    }

    /// The value as HomeKit takes it for a write.
    var homeKitValue: Any {
        switch self {
        case .bool(let value): return NSNumber(value: value)
        case .int(let value): return NSNumber(value: value)
        case .double(let value): return NSNumber(value: value)
        case .string(let value): return value
        case .data(let value): return value
        case .list(let values): return values.map(\.homeKitValue)
        }
    }
}
#endif
