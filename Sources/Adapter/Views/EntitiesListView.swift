//
//  EntitiesListView.swift
//
//
//  Created by Julian Kahnert on 14.11.25.
//

#if canImport(SwiftUI)
import HAHomeKitModels
import SwiftUI

/// The last reports the adapter passed on, as HomeKit sent them: the type's name where the generated table knows
/// it (the UUID otherwise) and the raw value. What they mean is for the server.
struct EntitiesListView: View {
    let reports: [RawReport]
    @Binding var showSettings: Bool

    var body: some View {
        List(reports.reversed(), id: \.self) { (report: RawReport) in
            VStack(alignment: .leading) {
                HStack {
                    Text(report.timestamp.formatted(date: .numeric, time: .standard))
                        .foregroundColor(.gray)

                    Text(Self.typeName(report.type))
                    Spacer()
                    Text(Self.valueText(report.value))
                }
                Text(report.address.characteristic)
                    .foregroundColor(.gray)
                    .font(.caption)
            }
        }
        .toolbar {
            ToolbarItem {
                Button(String(localized: "Preferences", bundle: .module), systemImage: "gear") {
                    showSettings.toggle()
                }
            }
        }
    }

    static func typeName(_ type: String) -> String {
        if let known = HomeKitCharacteristicType(rawValue: type.uppercased()) {
            return "\(known)"
        }
        if let vendor = HomeKitVendorCharacteristicType(rawValue: type.uppercased()) {
            return "\(vendor)"
        }
        return type
    }

    static func valueText(_ value: RawValue?) -> String {
        switch value {
        case nil: return "–"
        case .bool(let value): return "\(value)"
        case .int(let value): return "\(value)"
        case .double(let value): return value.formatted(.number.precision(.fractionLength(0...2)))
        case .string(let value): return value
        case .data(let value): return "\(value.count) bytes"
        case .list(let values): return values.map { valueText($0) }.joined(separator: ", ")
        }
    }
}

#Preview {
    EntitiesListView(
        reports: [],
        showSettings: .constant(false)
    )
}
#endif
