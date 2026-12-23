import SwiftUI
import FossilKit
import FossilBLE

/// Apple Health export: toggle plus a one-time backfill of history already on the phone.
struct HealthSection: View {
    @Environment(AppModel.self) private var model
    @State private var exporting = false

    var body: some View {
        @Bindable var model = model
        Section {
            Toggle(isOn: Binding(get: { model.settings.healthEnabled }, set: { on in
                guard on else { model.settings.healthEnabled = false; return }
                Task { model.settings.healthEnabled = await model.services.health.requestAuthorization() }
            })) { SettingLabel("Apple Health", icon: "heart.fill", color: .pink) }
            if model.settings.healthEnabled {
                Button(exporting ? "Saving…" : "Save Last 30 Days Now") {
                    exporting = true
                    Task {
                        let samples = (0..<30).flatMap { model.activity.samples(on: Calendar.current.date(byAdding: .day, value: -$0, to: Date())!) }
                        let n = await model.services.health.save(samples: samples, workouts: model.activity.workouts, identity: model.identity)
                        model.show("Saved \(n) items to Apple Health")
                        exporting = false
                    }
                }
                .disabled(exporting)
            }
        } footer: {
            Text("Steps, heart rate and workouts are added to Health after each sync.")
        }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    /// `-startTab developer` (and `-developerPage …`) opens Developer at launch.
    @State private var showDeveloper = UserDefaults.standard.string(forKey: "startTab") == "developer"

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                NavigationLink { AboutWatchView() } label: {
                    SettingLabel(model.settings.knownWatch?.name ?? "Watch", icon: "applewatch", color: .blue,
                                 value: model.identity?.firmware.raw)
                }
            }

            Section {
                Toggle(isOn: $model.settings.weatherEnabled) { SettingLabel("Weather", icon: "cloud.sun.fill", color: .cyan) }
                if model.settings.weatherEnabled {
                    Picker("Temperature", selection: $model.settings.weatherUseFahrenheit) {
                        Text("°C").tag(false); Text("°F").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
                Toggle(isOn: $model.settings.calendarEnabled) { SettingLabel("Calendar", icon: "calendar", color: .red) }
                Toggle(isOn: $model.settings.musicBridgeEnabled) { SettingLabel("Music Controls", icon: "music.note", color: .pink) }
                Toggle(isOn: $model.settings.callAlertsEnabled) { SettingLabel("Incoming Calls", icon: "phone.fill", color: .green) }
            } header: {
                Text("From Your iPhone")
            } footer: {
                Text("Weather and upcoming events appear on watchfaces that show them. Music controls work with the Music app.")
            }
            .onChange(of: model.settings) { model.services.applySettings() }

            if HealthSync.isAvailable { HealthSection() }

            Section {
                Toggle("Reconnect Automatically", isOn: $model.settings.autoReconnect)
                Toggle("Sync Activity on Connect", isOn: $model.settings.fetchActivityOnConnect)
            } header: {
                Text("Connection")
            }

            Section {
                NavigationLink { PermissionsView() } label: { SettingLabel("Permissions", icon: "checkmark.shield.fill", color: .indigo) }
            }

            Section {
                NavigationLink { DeveloperView() } label: { SettingLabel("Developer", icon: "hammer.fill", color: .gray) }
            } footer: {
                Text("Version \(GitCommit.versionText)")
            }
        }
        .navigationTitle("Settings")
        .navigationDestination(isPresented: $showDeveloper) { DeveloperView() }
    }
}

/// Details of the paired watch, its key, and forgetting it.
struct AboutWatchView: View {
    @Environment(AppModel.self) private var model
    @State private var editingKey = false
    @State private var confirmForget = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                LabeledContent("Model", value: model.identity?.modelName ?? "—")
                LabeledContent("Firmware", value: model.identity?.firmware.raw ?? "—")
                if let serial = model.identity?.serialNumber { LabeledContent("Serial Number", value: serial).textSelection(.enabled) }
                if let b = model.battery { LabeledContent("Battery", value: "\(b)%") }
            }
            if let known = model.settings.knownWatch, !known.isDemo {
                Section {
                    Button(KeyStore.key(for: known.id) == nil ? "Add Watch Key" : "Change Watch Key") { editingKey = true }
                    Toggle("Confirm on Watch", isOn: $model.settings.watch.confirmOnWatch)
                } footer: {
                    Text("The key unlocks activity, time and settings. With Confirm on Watch, newer firmware asks you to press a button when the phone connects.")
                }
            }
            Section {
                Button("Forget This Watch", role: .destructive) { confirmForget = true }
            }
        }
        .navigationTitle(model.identity?.modelName ?? "Watch")
        .sheet(isPresented: $editingKey) { WatchKeySheet() }
        .confirmationDialog("Forget \(model.settings.knownWatch?.name ?? "watch")?", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("Forget", role: .destructive) { Task { await model.forget() } }
        } message: {
            Text("Disconnects and deletes the stored key. Activity history on this phone is kept.")
        }
    }
}

/// Key entry for the paired watch; reconnects with the new key.
struct WatchKeySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let known = model.settings.knownWatch {
            KeyEntrySheet(watch: DiscoveredWatch(id: known.id, name: known.name, rssi: 0, alreadyConnected: false),
                          initialKey: KeyStore.key(for: known.id)?.hex ?? "") { key in
                dismiss()
                Task { await model.pair(known, key: key) }
            }
        }
    }
}
