import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// The recording on the locked screen and in the Dynamic Island.
struct RecordingWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingAttributes.self) { context in
            HStack(spacing: 12) {
                RecordingDot(phase: context.state.phase)
                VStack(alignment: .leading, spacing: 2) {
                    RecordingClock(state: context.state).font(.title2.weight(.medium))
                    Text(context.isStale ? tr("Open Noter to check the recording.") : context.state.phase.text).font(.footnote).foregroundStyle(Color(\.secondary))
                }
                Spacer(minLength: 0)
                RecordingButtons(phase: context.state.phase)
            }
            .padding(.horizontal, 18).padding(.vertical, 14).foregroundStyle(Color(\.text)).environment(\.locale, Language.current.locale)
            .activityBackgroundTint(Color(\.content))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 10) {
                        RecordingDot(phase: context.state.phase)
                        RecordingClock(state: context.state).font(.title2.weight(.medium))
                    }
                    .padding(.leading, 6).frame(maxHeight: .infinity)
                }
                DynamicIslandExpandedRegion(.trailing) { RecordingButtons(phase: context.state.phase) }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(context.isStale ? tr("Open Noter to check the recording.") : context.state.phase.text).font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 6)
                }
            } compactLeading: {
                RecordingDot(phase: context.state.phase).padding(.leading, 4)
            } compactTrailing: {
                // A running clock takes all the width it can get.
                RecordingClock(state: context.state).font(.footnote).frame(maxWidth: 48).multilineTextAlignment(.trailing)
            } minimal: {
                RecordingDot(phase: context.state.phase)
            }
        }
    }
}

extension RecordingAttributes.ContentState.Phase {
    var text: String {
        switch self {
        case .recording: tr("Recording")
        case .paused: tr("Recording paused")
        case .interrupted: tr("Waiting for a call")
        }
    }
}

private struct RecordingDot: View {
    let phase: RecordingAttributes.ContentState.Phase
    var body: some View { Circle().fill(.red).frame(width: 10, height: 10).opacity(phase == .recording ? 1 : 0.4).accessibilityLabel(phase.text) }
}

private struct RecordingClock: View {
    let state: RecordingAttributes.ContentState

    var body: some View {
        Group {
            // The longest time that iOS keeps a Live Activity.
            if state.phase == .recording { Text(timerInterval: state.start...state.start.addingTimeInterval(12 * 3600), countsDown: false) } else { Text(state.seconds.clock) }
        }
        .monospacedDigit().lineLimit(1)
    }
}

private struct RecordingButtons: View {
    let phase: RecordingAttributes.ContentState.Phase

    var body: some View {
        HStack(spacing: 8) {
            let held = phase != .recording
            button(held ? "play.fill" : "pause.fill", held ? tr("Continue recording") : tr("Pause recording"), held ? .resume : .pause)
            button("stop.fill", tr("Stop recording"), .stop).foregroundStyle(.red)
        }
    }

    private func button(_ symbol: String, _ label: String, _ action: RecordingAction) -> some View {
        Button(intent: RecordingIntent(action)) { Image(systemName: symbol).font(.title3).frame(width: 44, height: 44).background(.fill.tertiary, in: Circle()) }
            .buttonStyle(.plain).accessibilityLabel(label)
    }
}
