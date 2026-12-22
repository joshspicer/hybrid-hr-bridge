import SwiftUI
import FossilKit

/// iOS Settings-style row label: a white glyph on a small colored rounded square.
struct SettingLabel: View {
    let title: String
    let icon: String
    let color: Color
    var value: String?

    init(_ title: String, icon: String, color: Color, value: String? = nil) {
        self.title = title; self.icon = icon; self.color = color; self.value = value
    }

    var body: some View {
        HStack {
            Label {
                Text(title)
            } icon: {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 29, height: 29)
                    .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            if let value {
                Spacer()
                Text(value).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

/// Footer under watch settings: changes save themselves; says when they're waiting for the watch.
struct WatchSyncFooter: View {
    @Environment(AppModel.self) private var model
    var note: String?

    var body: some View {
        let status = model.watchSettingsStatus
        VStack(alignment: .leading, spacing: 6) {
            if let note { Text(note) }
            if status.pending {
                Label(status.text, systemImage: model.isConnected ? "arrow.triangle.2.circlepath" : "clock")
                    .foregroundStyle(.orange)
            }
        }
        .animation(.default, value: status.pending)
    }
}

/// Human names for watch app identifiers ("ringPhoneApp" → "Ring Phone", "DefaultWatchface" → "Default Watchface").
enum WatchAppName {
    /// Stock apps on the Hybrid HR (names from Gadgetbridge FossilHRWatchAdapter / the button picker).
    private static let known: [String: String] = [
        "weatherApp": "Weather", "commuteApp": "Commute", "launcherApp": "Main Menu", "musicApp": "Music",
        "stopwatchApp": "Stopwatch", "timerApp": "Timer", "wellnessApp": "Wellness", "ringPhoneApp": "Find Phone",
        "workoutApp": "Workout", "notificationsPanelApp": "Notifications",
        "worldclockApp": "World Clock", "AlexaApp": "Alexa", "navigationApp": "Navigation", "settingApp": "Settings",
        "faceRefresh": "Refresh Face", "faceZone": "Second Time Zone on Hands", "faceMore": "More Info",
    ]

    static func display(_ name: String) -> String {
        if let k = known[name] { return k }
        if let slot = ShortcutButtons.slot(of: name) { return "Shortcut (\(ShortcutButtons.title(slot)))" }
        var base = name
        if base.hasSuffix("App"), base.count > 3 { base.removeLast(3) }
        var out = ""
        for (i, c) in base.enumerated() {
            if c == "_" || c == "-" { out.append(" "); continue }
            if i > 0, c.isUppercase, let last = out.last, last.isLowercase || last.isNumber { out.append(" ") }
            out.append(i == 0 ? Character(c.uppercased()) : c)
        }
        return out
    }

    static func icon(_ name: String) -> String {
        switch name {
        case "weatherApp": "cloud.sun.fill"
        case "commuteApp": "car.fill"
        case "launcherApp": "square.grid.2x2.fill"
        case "musicApp": "music.note"
        case "stopwatchApp": "stopwatch.fill"
        case "timerApp": "timer"
        case "wellnessApp": "heart.fill"
        case "ringPhoneApp": "iphone.radiowaves.left.and.right"
        case "workoutApp": "figure.run"
        case "notificationsPanelApp": "bell.fill"
        case "settingApp": "gearshape.fill"
        case "worldclockApp": "globe"
        case "navigationApp": "location.fill"
        case "AlexaApp": "mic.fill"
        default: "app.fill"
        }
    }
}

extension View {
    /// A List row with no background and no insets, for cards and custom rows.
    func bareRow() -> some View {
        listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
    }
}
