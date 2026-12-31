import ActivityKit
import SwiftUI
import WidgetKit

@main
struct WorkoutActivityWidget: Widget {
    private let accent = Color(red: 0.74, green: 0.98, blue: 0.65)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WorkoutActivityAttributes.self) { context in
            HStack(spacing: 12) {
                Image(systemName: "figure.strengthtraining.traditional")
                    .font(.title2).foregroundStyle(accent)
                Text(title(context)).font(.headline).lineLimit(2)
                Spacer(minLength: 0)
                metric(context)
            }
            .padding(16)
            .foregroundStyle(.white)
            .activityBackgroundTint(Color(white: 0.10))
            .activitySystemActionForegroundColor(accent)
            .widgetURL(WorkoutActivityAttributes.homeURL)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "figure.strengthtraining.traditional")
                        .font(.title3).foregroundStyle(accent)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    metric(context)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(title(context)).font(.headline).lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                }
            } compactLeading: {
                Image(systemName: "figure.strengthtraining.traditional").foregroundStyle(accent)
            } compactTrailing: {
                metric(context, compact: true)
            } minimal: {
                Image(systemName: context.isStale ? "applewatch" : "figure.strengthtraining.traditional")
                    .foregroundStyle(accent)
            }
            .widgetURL(WorkoutActivityAttributes.homeURL)
            .keylineTint(accent)
        }
    }

    private func title(_ context: ActivityViewContext<WorkoutActivityAttributes>) -> String {
        context.isStale ? "Waiting for Apple Watch" : context.state.title
    }

    /// Read from a phone on the bench, so as large as the card allows.
    private func size(_ compact: Bool) -> Font {
        compact ? .subheadline.weight(.semibold) : .system(.title, design: .rounded, weight: .semibold)
    }

    @ViewBuilder
    private func metric(_ context: ActivityViewContext<WorkoutActivityAttributes>, compact: Bool = false) -> some View {
        if context.isStale || context.state.phase == .interrupted {
            Image(systemName: "applewatch")
                .accessibilityLabel("Waiting for Apple Watch")
        } else if context.state.phase == .lifting, context.state.reps > 0 {
            Text(compact ? context.state.reps.formatted() : context.state.repsText)
                .accessibilityLabel("\(context.state.reps.formatted()) repetitions")
                .font(size(compact)).monospacedDigit().lineLimit(1)
        } else if context.state.phase == .resting, let since = context.state.since {
            Text(since, style: .timer)
                .font(size(compact)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                .multilineTextAlignment(.trailing)
                .frame(width: compact ? 44 : 88)
                .accessibilityLabel("Elapsed rest")
        } else {
            Image(systemName: "applewatch")
                .accessibilityLabel(context.state.title)
        }
    }
}
