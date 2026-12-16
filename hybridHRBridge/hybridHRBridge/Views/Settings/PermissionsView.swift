import SwiftUI
import CoreBluetooth
import EventKit
import UserNotifications
import MediaPlayer
import CoreLocation
import AlarmKit
import Intents

/// Settings ▸ Permissions: every permission the app uses, its state, and a button to ask for it (or, once
/// iOS has an answer, to open this app's page in iPhone Settings, since iOS asks only once).
struct PermissionsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var states: [Permission: PermissionState] = [:]

    var body: some View {
        Form {
            Section {
                ForEach(Permission.allCases, id: \.self) { p in row(p) }
            } footer: {
                Text("Each is asked for only when a feature needs it. Allow All asks for everything not yet decided; anything turned off has to be turned on in iPhone Settings.")
            }
            Section {
                Button("Allow All", systemImage: "checkmark.shield") { Task { await allowAll() } }
                    .disabled(!states.values.contains(.notAsked))
                Button("Open iPhone Settings", systemImage: "gear") { openSettings() }
            }
            Section {
                LabeledContent("Focus Filter") {
                    status(model.settings.focusFilterSeen ? .allowed : .notAsked, allowed: "Set up", notAsked: "Not set up")
                }
            } header: {
                Text("Focus Filter")
            } footer: {
                Text("Focus Status only tells the app that some Focus is on, and only while the app runs. For a moon that follows chosen Focuses even when the app is closed, add this app's filter to them: iPhone Settings ▸ Focus ▸ (a Focus) ▸ Add Filter ▸ Hybrid HR Bridge. Once it has run, the filter decides. It shows as set up once a Focus has turned on or off with it.")
            }
        }
        .navigationTitle("Permissions")
        .task { await reload() }
        .onChange(of: scenePhase) { if scenePhase == .active { Task { await reload() } } } // back from Settings
    }

    private func row(_ p: Permission) -> some View {
        let state = states[p] ?? .unknown
        return HStack {
            Label { VStack(alignment: .leading) { Text(p.title); Text(p.purpose).font(.caption).foregroundStyle(.secondary) } }
                  icon: { Image(systemName: p.symbol) }
            Spacer()
            if state == .notAsked, p.canAsk {
                Button("Allow") { Task { await request(p); await reload() } }.buttonStyle(.bordered)
            } else if state == .denied {
                Button("Settings") { openSettings() }.buttonStyle(.bordered).tint(.orange)
            } else {
                status(state)
            }
        }
    }

    private func status(_ s: PermissionState, allowed: String = "Allowed", notAsked: String = "Not asked") -> some View {
        switch s {
        case .allowed: Text(allowed).foregroundStyle(.green)
        case .denied: Text("Off").foregroundStyle(.orange)
        case .notAsked: Text(notAsked).foregroundStyle(.secondary)
        case .unknown, .unavailable: Text(s == .unavailable ? "Not on this iPhone" : "—").foregroundStyle(.secondary)
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    private func allowAll() async {
        for p in Permission.allCases where states[p] == .notAsked && p.canAsk { await request(p) }
        await reload()
    }

    private func reload() async {
        var s: [Permission: PermissionState] = [:]
        for p in Permission.allCases { s[p] = await state(p) }
        states = s
    }

    private func state(_ p: Permission) async -> PermissionState {
        switch p {
        case .bluetooth:
            switch CBManager.authorization {
            case .allowedAlways: return .allowed
            case .notDetermined: return .notAsked
            default: return .denied
            }
        case .notifications:
            switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
            case .authorized, .provisional, .ephemeral: return .allowed
            case .notDetermined: return .notAsked
            default: return .denied
            }
        case .calendar:
            switch EKEventStore.authorizationStatus(for: .event) {
            case .fullAccess: return .allowed
            case .notDetermined: return .notAsked
            default: return .denied
            }
        case .focus:
            switch FocusStatus.authorization {
            case .authorized: return .allowed
            case .notDetermined: return .notAsked
            default: return .denied
            }
        case .location:
            switch model.services.weather.authorizationStatus {
            case .authorizedWhenInUse, .authorizedAlways: return .allowed
            case .notDetermined: return .notAsked
            default: return .denied
            }
        case .music:
            switch MPMediaLibrary.authorizationStatus() {
            case .authorized: return .allowed
            case .notDetermined: return .notAsked
            default: return .denied
            }
        case .health:
            // iOS doesn't say whether reading was allowed, only whether this app may write.
            guard HealthSync.isAvailable else { return .unavailable }
            return model.services.health.canWriteSteps ? .allowed : .notAsked
        case .alarms:
            guard #available(iOS 26.0, *) else { return .unavailable }
            switch AlarmManager.shared.authorizationState {
            case .authorized: return .allowed
            case .notDetermined: return .notAsked
            default: return .denied
            }
        case .backgroundRefresh:
            switch UIApplication.shared.backgroundRefreshStatus {
            case .available: return .allowed
            default: return .denied
            }
        }
    }

    private func request(_ p: Permission) async {
        switch p {
        case .bluetooth: break
        case .notifications: _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        case .calendar: _ = try? await EKEventStore().requestFullAccessToEvents()
        case .focus:
            _ = await FocusStatus.requestAuthorization()
            FocusStatus.refresh(model)
            await model.updateWatchFace()
        case .location:
            model.services.weather.requestPermission()
            try? await Task.sleep(for: .seconds(1)) // the answer arrives through the delegate
        case .music: _ = await MPMediaLibrary.requestAuthorization()
        case .health: _ = await model.services.health.requestAuthorization()
        case .alarms: _ = await PhoneBackupAlarms.requestAuthorization()
        case .backgroundRefresh: break
        }
        log.info("Permissions", "asked for \(p.title): now \(await state(p))")
    }
}

enum PermissionState { case allowed, denied, notAsked, unknown, unavailable }

enum Permission: CaseIterable {
    case bluetooth, notifications, calendar, focus, location, music, health, alarms, backgroundRefresh

    var title: String {
        switch self {
        case .bluetooth: "Bluetooth"
        case .notifications: "Notifications"
        case .calendar: "Calendar"
        case .focus: "Focus Status"
        case .location: "Location"
        case .music: "Apple Music"
        case .health: "Apple Health"
        case .alarms: "Alarms"
        case .backgroundRefresh: "Background App Refresh"
        }
    }

    var purpose: String {
        switch self {
        case .bluetooth: "Talking to your watch"
        case .notifications: "Shortcut prompts and alerts"
        case .calendar: "Next event on the watchface"
        case .focus: "Moon on the watchface while a Focus is on"
        case .location: "Weather, and the face's rain and temperature"
        case .music: "Music controls on the watch"
        case .health: "Saving steps, heart rate and workouts"
        case .alarms: "Backup alarms on this iPhone"
        case .backgroundRefresh: "Syncing while the app is closed (iPhone Settings only)"
        }
    }

    var symbol: String {
        switch self {
        case .bluetooth: "dot.radiowaves.left.and.right"
        case .notifications: "bell.badge"
        case .calendar: "calendar"
        case .focus: "moon.fill"
        case .location: "location"
        case .music: "music.note"
        case .health: "heart"
        case .alarms: "alarm"
        case .backgroundRefresh: "arrow.clockwise"
        }
    }

    /// Bluetooth is asked for at first launch (the app needs it to start) and Background App Refresh is
    /// only a switch in iPhone Settings; iOS asks about the rest once, from here or when a feature needs it.
    var canAsk: Bool { self != .backgroundRefresh && self != .bluetooth }
}
