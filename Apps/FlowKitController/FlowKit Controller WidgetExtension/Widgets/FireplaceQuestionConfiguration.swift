//
//  FireplaceQuestionConfiguration.swift
//  FlowKit Controller
//

import Controller
import SwiftUI
import WidgetKit

/// The fireplace question "Ist der Kamin noch an?" and the reminder "Ist der Kamin an?" with their answers on the Lock Screen and in the Dynamic Island.
struct FireplaceQuestionConfiguration: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FireplaceAttributes.self) { context in
            FireplaceQuestionLiveActivityView(contentState: context.state, isStale: context.isStale)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "flame.fill")
                        .foregroundStyle(.orange)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    FireplaceQuestionCountdown(contentState: context.state)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        FireplaceQuestionTitle(kind: context.state.kind)
                            .font(.headline)
                        FireplaceQuestionButtons(contentState: context.state)
                    }
                }
            } compactLeading: {
                Image(systemName: "flame.fill")
                    .foregroundStyle(.orange)
            } compactTrailing: {
                FireplaceQuestionCountdown(contentState: context.state)
            } minimal: {
                Image(systemName: "flame.fill")
                    .foregroundStyle(.orange)
            }
            .keylineTint(.orange)
        }
    }
}
