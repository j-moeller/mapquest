import ActivityKit
import SwiftUI
import WidgetKit

/// MapQuest's widget extension: the recording on the lock screen and in the Dynamic Island.
@main
struct MapQuestWidgets: WidgetBundle {
    var body: some Widget {
        RecordingLiveActivity()
    }
}

/// The recording under way: how long, how far walked, how much area uncovered, how many
/// sights found and captured. A tap opens the app.
struct RecordingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingActivityAttributes.self) { context in
            RecordingLockScreenView(context: context)
                .activityBackgroundTint(Color.black.opacity(0.6))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label {
                        Text(context.state.walked)
                    } icon: {
                        Image(systemName: "figure.walk")
                            .foregroundStyle(RecordingPalette.walked)
                    }
                    .font(.headline.monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    RecordingTimer(start: context.attributes.start)
                        .font(.headline.monospacedDigit())
                        .frame(maxWidth: 90, alignment: .trailing)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 8) {
                        RecordingStat(value: context.state.uncovered, label: context.attributes.labels.uncovered,
                                      symbol: "square.dashed.inset.filled", tint: RecordingPalette.uncovered)
                        RecordingStat(value: String(context.state.sightsFound), label: context.attributes.labels.found,
                                      symbol: "binoculars.fill", tint: RecordingPalette.found)
                        RecordingStat(value: String(context.state.sightsCaptured), label: context.attributes.labels.captured,
                                      symbol: "camera.fill", tint: RecordingPalette.captured)
                    }
                    .padding(.top, 4)
                }
            } compactLeading: {
                Image(systemName: "figure.walk")
                    .foregroundStyle(RecordingPalette.walked)
            } compactTrailing: {
                RecordingTimer(start: context.attributes.start)
                    .font(.caption.monospacedDigit())
                    .frame(maxWidth: 52, alignment: .trailing)
            } minimal: {
                Image(systemName: "figure.walk")
                    .foregroundStyle(RecordingPalette.walked)
            }
            .keylineTint(RecordingPalette.walked)
        }
    }
}

/// The colours of the app's recording summary.
enum RecordingPalette {
    static let walked = Color.green
    static let uncovered = Color.orange
    static let found = Color.orange
    static let captured = Color(red: 0.98, green: 0.78, blue: 0.25)
    static let recording = Color.red
}

/// The time since recording started, running by itself ("12:34", "1:02:03").
struct RecordingTimer: View {
    let start: Date

    var body: some View {
        Text(start, style: .timer)
            .multilineTextAlignment(.trailing)
    }
}

/// The lock screen (and the banner on phones without a Dynamic Island).
struct RecordingLockScreenView: View {
    let context: ActivityViewContext<RecordingActivityAttributes>

    var body: some View {
        let labels = context.attributes.labels
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(context.isStale ? Color.gray : RecordingPalette.recording)
                    .frame(width: 9, height: 9)
                Text(context.isStale ? labels.stale : labels.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                RecordingTimer(start: context.attributes.start)
                    .font(.title3.bold().monospacedDigit())
                    .frame(maxWidth: 120, alignment: .trailing)
            }
            HStack(spacing: 6) {
                RecordingStat(value: context.state.walked, label: labels.walked,
                              symbol: "figure.walk", tint: RecordingPalette.walked)
                RecordingStat(value: context.state.uncovered, label: labels.uncovered,
                              symbol: "square.dashed.inset.filled", tint: RecordingPalette.uncovered)
                RecordingStat(value: String(context.state.sightsFound), label: labels.found,
                              symbol: "binoculars.fill", tint: RecordingPalette.found)
                RecordingStat(value: String(context.state.sightsCaptured), label: labels.captured,
                              symbol: "camera.fill", tint: RecordingPalette.captured)
            }
        }
        .padding(16)
        .foregroundStyle(.white)
    }
}

/// One figure with its symbol and label.
struct RecordingStat: View {
    let value: String
    let label: String
    let symbol: String
    let tint: Color

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.footnote)
                .foregroundStyle(tint)
            Text(value)
                .font(.subheadline.bold().monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.75))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
    }
}
