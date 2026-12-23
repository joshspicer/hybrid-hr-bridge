import SwiftUI
import FossilKit

/// Home: the watch at a glance, a few one-tap actions, and the watch settings you change most.
/// Diagnostics and protocol tools live in Settings ▸ Developer.
struct DashboardView: View {
    @Environment(AppModel.self) private var model
    @State private var editingKey = false
    /// `-openPage buttons|notifications|replies|goals|workouts|general|alarms|about` opens a page at launch (screenshots).
    @State private var page = UserDefaults.standard.string(forKey: "openPage")

    var body: some View {
        List {
            Section { WatchHero() }

            if model.isConnected && !model.authenticated {
                Section {
                    Button { editingKey = true } label: {
                        ProblemLabel(title: "Add your watch key", detail: "Needed for activity, time and settings.", icon: "key.fill")
                    }
                }
            } else if !model.isConnected, let problem = model.bluetoothProblem {
                Section { ProblemLabel(title: "Can't use Bluetooth", detail: problem, icon: "exclamationmark.triangle.fill") }
            } else if case .failed(let reason) = model.link {
                Section { ProblemLabel(title: "Couldn't reach your watch", detail: reason, icon: "exclamationmark.triangle.fill") }
            }

            Section { QuickActions().bareRow() }

            Section { TodayCard() }

            AlarmsCard()

            Section {
                NavigationLink { ButtonSettings() } label: { SettingLabel("Buttons", icon: "button.programmable", color: .indigo) }
                NavigationLink { NotificationSettings() } label: { SettingLabel("Notifications", icon: "bell.badge.fill", color: .red) }
                NavigationLink { GoalSettings() } label: {
                    SettingLabel("Goals & Reminders", icon: "figure.walk", color: .green, value: "\(model.settings.stepGoal.formatted()) steps")
                }
                NavigationLink { GeneralWatchSettings() } label: { SettingLabel("Vibration & Units", icon: "slider.horizontal.3", color: .gray) }
            } header: {
                Text("Watch Settings")
            } footer: {
                WatchSyncFooter()
            }
        }
        .listSectionSpacing(.compact)
        .navigationTitle(model.settings.knownWatch?.name ?? "Watch")
        .refreshable { await model.refreshConfiguration() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { ConnectionMenu() }
        }
        .sheet(isPresented: $editingKey) { WatchKeySheet() }
        .navigationDestination(item: $page) { page in
            switch page {
            case "buttons": ButtonSettings()
            case "notifications": NotificationSettings()
            case "replies": QuickReplySettings()
            case "goals": GoalSettings()
            case "workouts": WorkoutDetectionSettings()
            case "general": GeneralWatchSettings()
            case "about": AboutWatchView()
            default: AlarmSettings()
            }
        }
    }
}

/// A friendly problem line with an orange glyph.
struct ProblemLabel: View {
    let title: String
    let detail: String
    let icon: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(.primary)
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        } icon: { Image(systemName: icon).foregroundStyle(.orange) }
    }
}

/// Watch glyph, model, connection state and battery.
struct WatchHero: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: model.isDemo ? "applewatch.side.right" : "applewatch")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(model.isConnected ? Color.accentColor : .secondary)
                .frame(width: 60, height: 60)
                .background(Color(.systemGroupedBackground), in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(model.identity?.modelName ?? "Hybrid HR").font(.headline)
                LinkStatus()
            }
            Spacer()
            trailing
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var trailing: some View {
        if model.isConnected, let battery = model.battery {
            VStack(spacing: 2) {
                Image(systemName: Self.batteryIcon(battery)).font(.title3)
                    .foregroundStyle(battery < 15 ? .red : .green)
                Text("\(battery)%").font(.footnote.weight(.medium)).monospacedDigit()
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Battery \(battery) percent")
        } else if case .connecting = model.link {
            ProgressView()
        } else if !model.isConnected, let known = model.settings.knownWatch {
            Button("Connect") { Task { await model.connect(known) } }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                .accessibilityIdentifier("connect")
        }
    }

    static func batteryIcon(_ pct: Int) -> String {
        switch pct {
        case ..<15: "battery.0percent"
        case ..<40: "battery.25percent"
        case ..<65: "battery.50percent"
        case ..<90: "battery.75percent"
        default: "battery.100percent"
        }
    }
}

/// Round one-tap actions.
struct QuickActions: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let faces = model.apps.filter(\.isWatchface)
        HStack(spacing: 0) {
            action("Find", "dot.radiowaves.left.and.right") { await model.findWatch() }
            action("Sync", "arrow.triangle.2.circlepath") { await model.fetchActivity() }
            Menu {
                ForEach(faces) { face in
                    Button(WatchAppName.display(face.name)) { Task { await model.activate(face) } }
                }
            } label: {
                circle("Watchface", "clock.fill")
            }
            .buttonStyle(.plain)
            .disabled(faces.isEmpty)
            if model.settings.weatherEnabled {
                action("Weather", "cloud.sun.fill") { await model.sendWeather() }
            }
        }
        .disabled(!model.isConnected || model.busy != nil)
        .padding(.vertical, 2)
    }

    private func action(_ title: String, _ icon: String, _ run: @escaping () async -> Void) -> some View {
        Button { Task { await run() } } label: { circle(title, icon) }
            .buttonStyle(.plain)
    }

    private func circle(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .frame(width: 52, height: 52)
                .background(Color(.secondarySystemGroupedBackground), in: Circle())
                .foregroundStyle(Color.accentColor)
            Text(title).font(.caption).foregroundStyle(Color.secondary)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}

/// Steps toward the goal, current heart rate, last sync.
struct TodayCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let steps = model.config?.stepCount
        let goal = max(model.config?.stepGoal ?? model.settings.stepGoal, 1)
        HStack(spacing: 14) {
            ZStack {
                Circle().stroke(.orange.opacity(0.18), lineWidth: 6)
                Circle().trim(from: 0, to: min(Double(steps ?? 0) / Double(goal), 1))
                    .stroke(.orange, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: "shoeprints.fill").font(.caption).foregroundStyle(.orange)
            }
            .frame(width: 42, height: 42)
            VStack(alignment: .leading, spacing: 2) {
                Text(steps.map { $0.formatted() } ?? "—").font(.title3.weight(.semibold)).monospacedDigit()
                    .contentTransition(.numericText())
                Text("of \(goal.formatted()) steps").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            // Tap for a 30-second live reading; otherwise the last synced value (battery: live heart rate
            // keeps the watch's sensor and radio busy every second).
            Button { model.measureHeartRate() } label: {
                VStack(alignment: .trailing, spacing: 2) {
                    HStack(spacing: 4) {
                        Image(systemName: "heart.fill").foregroundStyle(.red).font(.subheadline)
                            .symbolEffect(.pulse, isActive: model.liveHeartRateRequested)
                        Text(heartRateText).font(.title3.weight(.semibold)).monospacedDigit()
                    }
                    // Relative text is formatted once; the timeline re-evaluates it ("Synced 5 minutes ago").
                    TimelineView(.periodic(from: .now, by: 30)) { _ in
                        Text(heartRateCaption).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(!model.isConnected)
            .accessibilityHint("Measures your heart rate for 30 seconds")
        }
        .padding(.vertical, 4)
        // Live heart rate only while this card is on screen and the app is in front (battery: see
        // AppModel.updateLiveHeartRate).
        .onAppear { model.heartRateShown(true) }
        .onDisappear { model.heartRateShown(false) }
    }

    private var heartRateText: String {
        if model.liveHeartRateRequested { return model.heartRate.map { "\($0)" } ?? "…" }
        return model.activity.latestHeartRate().map { "\($0.bpm)" } ?? "—"
    }

    private var heartRateCaption: String {
        if model.liveHeartRateRequested { return "Live" }
        if let last = model.activity.latestHeartRate() {
            return "at \(last.at.formatted(date: .omitted, time: .shortened))" + (model.isConnected ? " · tap for live" : "")
        }
        return model.isConnected ? "Tap for live" : "Heart rate"
    }
}

/// Toolbar menu: connect/disconnect and less frequent actions.
struct ConnectionMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            if model.isConnected {
                Button("Set Time", systemImage: "clock") { Task { await model.syncTime() } }
                Button("Test Notification", systemImage: "bell") { Task { await model.sendTestNotification() } }
                Divider()
                Button("Disconnect", systemImage: "xmark.circle") { Task { await model.disconnect() } }
            } else if let known = model.settings.knownWatch {
                Button("Connect", systemImage: "link") { Task { await model.connect(known) } }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("Watch actions")
    }
}
