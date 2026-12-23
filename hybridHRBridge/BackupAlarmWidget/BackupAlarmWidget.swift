import SwiftUI
import WidgetKit
import AlarmKit
import AppIntents

/// The Live Activity for the iPhone backup alarm's countdown: after the watch alarm goes off, the iPhone
/// waits (5 minutes by default) and rings unless you tap I'm Up. AlarmKit runs the countdown and asks
/// this extension for its look (AlarmAttributes<BackupAlarmMetadata>); the alert itself is the system's.
@main
struct BackupAlarmWidgets: WidgetBundle {
    var body: some Widget { BackupAlarmLiveActivity() }
}

struct BackupAlarmLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AlarmAttributes<BackupAlarmMetadata>.self) { context in
            LockScreenView(context: context)
                .padding()
                .activityBackgroundTint(Color.black.opacity(0.6))
                .activitySystemActionForegroundColor(.orange)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.attributes.metadata?.title ?? "Alarm", systemImage: "alarm.fill")
                        .font(.headline).foregroundStyle(.orange).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Countdown(state: context.state).font(.title2.monospacedDigit())
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text(subtitle(context)).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        StopButton(id: context.state.alarmID)
                    }
                }
            } compactLeading: {
                Image(systemName: "alarm.fill").foregroundStyle(.orange)
            } compactTrailing: {
                Countdown(state: context.state).monospacedDigit().frame(maxWidth: 44)
            } minimal: {
                Image(systemName: "alarm.fill").foregroundStyle(.orange)
            }
            .keylineTint(.orange)
        }
    }
}

private func subtitle(_ context: ActivityViewContext<AlarmAttributes<BackupAlarmMetadata>>) -> String {
    if case .alert = context.state.mode { return "Ringing on iPhone" }
    return "iPhone rings at \(context.attributes.metadata?.ringsAt ?? "the end") unless you're up"
}

private struct LockScreenView: View {
    let context: ActivityViewContext<AlarmAttributes<BackupAlarmMetadata>>

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Label(context.attributes.metadata?.title ?? "Alarm", systemImage: "alarm.fill")
                    .font(.headline).foregroundStyle(.orange).lineLimit(1)
                Text(subtitle(context)).font(.caption).foregroundStyle(.secondary)
                Countdown(state: context.state).font(.system(size: 34, weight: .semibold).monospacedDigit())
            }
            Spacer()
            StopButton(id: context.state.alarmID)
        }
    }
}

/// Time left until the iPhone rings, counting down on its own (no updates needed).
private struct Countdown: View {
    let state: AlarmPresentationState

    var body: some View {
        switch state.mode {
        case .countdown(let c):
            Text(timerInterval: Date.now...c.fireDate, countsDown: true)
        case .paused(let p):
            Text(Duration.seconds(p.totalCountdownDuration - p.previouslyElapsedDuration), format: .time(pattern: .minuteSecond))
        default:
            Text("0:00")
        }
    }
}

private struct StopButton: View {
    let id: UUID

    var body: some View {
        Button(intent: StopBackupAlarmIntent(alarmID: id)) {
            Label("I'm Up", systemImage: "checkmark")
                .font(.headline)
        }
        .buttonStyle(.borderedProminent)
        .tint(.orange)
    }
}
