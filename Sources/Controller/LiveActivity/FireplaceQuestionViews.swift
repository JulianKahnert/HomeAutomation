//
//  FireplaceQuestionViews.swift
//  ControllerFeatures
//
//  The fireplace question "Ist der Kamin noch an?" on the Lock Screen and in the Dynamic Island.
//

#if os(iOS)
import AppIntents
import HAModels
import SwiftUI

/// The question with its answers, for the Lock Screen and the banner.
public struct FireplaceQuestionLiveActivityView: View {
    let contentState: FireplaceContentState
    let isStale: Bool

    /// - Parameter isStale: Past `endsAt` the server switches the fireplace off; the answers stay until the end arrives.
    public init(contentState: FireplaceContentState, isStale: Bool = false) {
        self.contentState = contentState
        self.isStale = isStale
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "flame.fill")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    FireplaceQuestionTitle(kind: contentState.kind)
                        .font(.headline)
                    FireplaceQuestionDeadlineText(contentState: contentState, isStale: isStale)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            FireplaceQuestionButtons(contentState: contentState)
        }
        .padding(14)
    }
}

/// "Ist der Kamin an?" (reminder) or "Ist der Kamin noch an?" (question).
public struct FireplaceQuestionTitle: View {
    let kind: FireplaceContentState.Kind

    public init(kind: FireplaceContentState.Kind) {
        self.kind = kind
    }

    public var body: some View {
        switch kind {
        case .reminder: Text("Is the fireplace on?", bundle: .module)
        case .question: Text("Is the fireplace still on?", bundle: .module)
        }
    }
}

/// "Nein" and "Ja", each answers through ``AnswerFireplaceQuestionIntent`` (question) or
/// ``AnswerFireplaceReminderIntent`` (reminder) without opening the app.
public struct FireplaceQuestionButtons: View {
    let contentState: FireplaceContentState

    public init(contentState: FireplaceContentState) {
        self.contentState = contentState
    }

    public var body: some View {
        switch contentState.kind {
        case .reminder: reminderButtons
        case .question: questionButtons
        }
    }

    private var reminderButtons: some View {
        HStack(spacing: 8) {
            Button(intent: AnswerFireplaceReminderIntent(roomId: contentState.roomId, isOn: false)) {
                Text("No", bundle: .module)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            Button(intent: AnswerFireplaceReminderIntent(roomId: contentState.roomId, isOn: true)) {
                Text("Yes, it's on", bundle: .module)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
        }
        .font(.subheadline.weight(.semibold))
    }

    private var questionButtons: some View {
        let roomId = contentState.roomId
        return HStack(spacing: 8) {
            Button(intent: AnswerFireplaceQuestionIntent(roomId: roomId, stillOn: false)) {
                Text("No, it's off", bundle: .module)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            Button(intent: AnswerFireplaceQuestionIntent(roomId: roomId, stillOn: true)) {
                Text("Yes, still on", bundle: .module)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
        }
        .font(.subheadline.weight(.semibold))
    }
}

private extension FireplaceContentState {
    /// Counts down to `endsAt` and stops at zero (`style: .timer` would count up again). A `pauseTime` would freeze
    /// the text at the range's length at that date, so it is left out: a timer interval ends at zero by itself.
    var countdown: Text {
        Text(timerInterval: countdownInterval(), countsDown: true, showsHours: false)
    }
}

/// "Ohne Antwort aus in 29:41" (question) or "Verschwindet in 29:41" (reminder, nothing once stale): a timer text,
/// which runs on without a new content state.
public struct FireplaceQuestionDeadlineText: View {
    let contentState: FireplaceContentState
    let isStale: Bool

    public init(contentState: FireplaceContentState, isStale: Bool) {
        self.contentState = contentState
        self.isStale = isStale
    }

    public var body: some View {
        if contentState.kind == .reminder {
            // Keeps its line when stale, so the buttons below do not jump.
            Text("Disappears in \(contentState.countdown)", bundle: .module)
                .monospacedDigit()
                .opacity(isStale ? 0 : 1)
        } else if isStale {
            Text("Turning off", bundle: .module)
        } else {
            Text("Off without an answer in \(contentState.countdown)", bundle: .module)
                .monospacedDigit()
        }
    }
}

/// The countdown alone, for the compact and the expanded Dynamic Island.
public struct FireplaceQuestionCountdown: View {
    let contentState: FireplaceContentState

    public init(contentState: FireplaceContentState) {
        self.contentState = contentState
    }

    public var body: some View {
        contentState.countdown
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: 48)
            .foregroundStyle(.orange)
    }
}

#Preview("Kamin-Erinnerung") {
    FireplaceQuestionLiveActivityView(contentState: FireplaceContentState(roomId: "",
                                                                          since: .now,
                                                                          endsAt: .now.addingTimeInterval(1_800),
                                                                          kind: .reminder))
}

#Preview("Kamin-Frage") {
    FireplaceQuestionLiveActivityView(contentState: FireplaceContentState(roomId: "",
                                                                          since: .now.addingTimeInterval(-7_200),
                                                                          endsAt: .now.addingTimeInterval(1_800)))
}
#endif
