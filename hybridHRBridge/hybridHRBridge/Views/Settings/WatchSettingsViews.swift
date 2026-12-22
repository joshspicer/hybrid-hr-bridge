import SwiftUI
import FossilKit

/// Physical button bindings (FossilHRWatchAdapter.overwriteButtons). Saved automatically.
struct ButtonSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let firmware = model.identity?.firmware ?? FirmwareVersion("")
        // Middle-hold is configurable on firmware 3.0 and newer (overwriteButtons).
        let middleHold = !firmware.isKnown || firmware >= FirmwareVersion(major: 3, minor: 0)
        Form {
            if lostBuiltInApps {
                Section {
                    Label("Your watch has none of its built-in apps (Main Menu, Notifications, Weather, Music…), so a button can only run a shortcut or a face action. A watch loses them when an app install is cut off by a dropped connection. Only the official Fossil or Skagen app can put them back.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }
            button("Top", "arrow.up.circle", press: 1, hold: 2)
            button("Middle", "circle.circle", press: 3, hold: middleHold ? 4 : nil)
            Section {
                row("Press", slot: 5)
                row("Hold", slot: 6)
            } header: {
                Label("Bottom", systemImage: "arrow.down.circle")
            } footer: {
                WatchSyncFooter(note: "A button only works with an app that's on your watch.")
            }
            Section {
                Text("Choose **Run a Shortcut** for a button, then type the shortcut's name exactly as it appears in the Shortcuts app. With this app open, the shortcut runs right away. Otherwise your iPhone shows a notification: tap it to run the shortcut.")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("With the At a Glance face showing, **Refresh Face** fetches fresh data (like flicking your wrist), **Second Time Zone on Hands** points the hands to it for 6 seconds, and **More Info** switches the pills to a second line for a minute.")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: {
                Text("Shortcuts & Face Actions")
            }
        }
        .navigationTitle("Buttons")
    }

    private func button(_ name: String, _ icon: String, press: Int, hold: Int?) -> some View {
        Section {
            row("Press", slot: press)
            if let hold { row("Hold", slot: hold) }
        } header: {
            Label(name, systemImage: icon)
        }
    }

    @ViewBuilder
    private func row(_ title: String, slot: Int) -> some View {
        @Bindable var model = model
        let keyPath = ShortcutButtons.positions.first { $0.slot == slot }!.keyPath
        let binding = $model.settings.watch.buttons[dynamicMember: keyPath]
        picker(title, binding, slot: slot)
        if binding.wrappedValue == ShortcutButtons.appName(slot) {
            ShortcutNameField(slot: slot)
        } else if isMissing(binding.wrappedValue) {
            // The watch only accepts installed apps for a button (overwriteButtons), so this one does nothing.
            Label("\(WatchAppName.display(binding.wrappedValue)) isn't on your watch, so this button does nothing. Pick another app or install it.",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.footnote).foregroundStyle(.orange)
        }
    }

    /// Seen on a real watch (2026-12-14): an APP_CODE upload cut off by a disconnect left only the apps we
    /// install. Gadgetbridge's wiki: the stock apps install only through the official app, and can't be redistributed.
    private var lostBuiltInApps: Bool {
        !model.apps.isEmpty && !model.apps.contains { InstalledApp.knownStockVersions[$0.name] != nil }
    }

    /// Set to an app the watch doesn't have (shortcut copies and face actions are handled elsewhere).
    private func isMissing(_ name: String) -> Bool {
        guard !model.apps.isEmpty, ShortcutButtons.slot(of: name) == nil, !ButtonLayout.faceActions.contains(name),
              name != "workoutApp" else { return false }
        return !model.apps.contains { $0.name == name }
    }

    /// Installed apps, then the stock ones, then the button's current app, so the menu always shows what's set.
    private func choices(current: String) -> [String] {
        var names = model.apps.filter { !$0.isWatchface && ShortcutButtons.slot(of: $0.name) == nil }.map(\.name)
        for stock in ["launcherApp", "notificationsPanelApp", "weatherApp", "commuteApp", "musicApp", "stopwatchApp", "timerApp", "wellnessApp", "ringPhoneApp"]
            where !names.contains(stock) { names.append(stock) }
        if !names.contains(current), ShortcutButtons.slot(of: current) == nil, !ButtonLayout.faceActions.contains(current) {
            names.append(current)
        }
        return names
    }

    private func picker(_ title: String, _ value: Binding<String>, slot: Int) -> some View {
        Picker(title, selection: value) {
            Label("Run a Shortcut", systemImage: "square.2.layers.3d").tag(ShortcutButtons.appName(slot))
            // Actions of the At a Glance face (FossilKit ButtonLayout.faceActions); other faces ignore them.
            Label("Refresh Face", systemImage: "arrow.clockwise").tag("faceRefresh")
            Label("Second Time Zone on Hands", systemImage: "globe").tag("faceZone")
            Label("More Info", systemImage: "info.circle").tag("faceMore")
            Divider()
            ForEach(choices(current: value.wrappedValue), id: \.self) { name in
                let missing = isMissing(name)
                Text(WatchAppName.display(name) + (missing ? " (not installed)" : "")).tag(name)
            }
        }
        .pickerStyle(.menu)
        .onChange(of: value.wrappedValue) { _, new in
            if new == ShortcutButtons.appName(slot) { Task { await model.requestNotificationPermission() } }
        }
    }
}

/// The shortcut name for one button, saved when editing ends (each save reaches the watch).
private struct ShortcutNameField: View {
    @Environment(AppModel.self) private var model
    let slot: Int
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack {
            TextField("Shortcut name", text: $text)
                .focused($focused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit(save)
            Button("Test") {
                save()
                Task { model.show(await model.runShortcut(slot: slot)) }
            }
            .buttonStyle(.borderless)
            .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .onAppear { text = model.settings.buttonShortcuts["\(slot)"] ?? "" }
        .onChange(of: focused) { _, isFocused in if !isFocused { save() } }
    }

    private func save() {
        let name = text.trimmingCharacters(in: .whitespaces)
        if model.settings.buttonShortcuts["\(slot)"] ?? "" != name { model.settings.buttonShortcuts["\(slot)"] = name }
    }
}

/// Notifications: how to turn on iOS notification sharing, quick replies, and a test.
struct NotificationSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Get iPhone notifications on your watch", systemImage: "bell.and.waves.left.and.right.fill")
                        .font(.headline)
                    Text("1. Open the iPhone **Settings** app ▸ **Bluetooth** ▸ ⓘ next to your watch, and turn on **Share System Notifications**.\n2. Choose the apps below.\n3. In iPhone Settings ▸ Notifications, those apps need to show on the Lock Screen.\n\nThe watch then gets notifications straight from iOS, even when this app isn't open.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
                // CBPeripheral.ancsAuthorized is unreliable: reported stuck at true or at false either way, and
                // on hardware it read false with the toggle on (2026-12-16). So it's shown as a hint, not a verdict.
                if let shared = model.notificationsShared {
                    Label(shared ? "iOS reports it's sharing notifications with the watch."
                                 : "iOS reports it isn't sharing notifications. This reading is often wrong: if Share System Notifications is on (step 1), that's what counts.",
                          systemImage: "info.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                NavigationLink { NotificationAppsView() } label: {
                    SettingLabel("Apps", icon: "app.badge.fill", color: .red, value: "\(model.settings.watch.notificationApps.count)")
                }
            }
            Section {
                NavigationLink { QuickReplySettings() } label: {
                    SettingLabel("Quick Replies", icon: "text.bubble.fill", color: .green, value: "\(model.settings.watch.quickReplies.count)")
                }
            }
            Section {
                Button("Send a Test Notification") { Task { await model.sendTestNotification() } }
                    .disabled(!model.isConnected)
                Button("Clear Test Notifications from Watch") { Task { await model.clearSentNotifications() } }
                    .disabled(!model.isConnected || model.sentNotificationIDs.isEmpty)
            } footer: {
                Text("To read and clear notifications on the watch itself, set a button to **Notifications** in Watch ▸ Buttons.")
            }
        }
        .navigationTitle("Notifications")
        .onAppear { model.refreshNotificationsShared() }
    }
}

/// Canned replies offered when rejecting a call on the watch. Saved automatically.
struct QuickReplySettings: View {
    @Environment(AppModel.self) private var model
    @State private var draft = ""
    @FocusState private var adding: Bool
    private let limit = 10

    var body: some View {
        @Bindable var model = model
        List {
            Section {
                ForEach($model.settings.watch.quickReplies.indices, id: \.self) { i in
                    TextField("Reply", text: $model.settings.watch.quickReplies[i])
                }
                .onDelete { model.settings.watch.quickReplies.remove(atOffsets: $0) }
                .onMove { model.settings.watch.quickReplies.move(fromOffsets: $0, toOffset: $1) }
                if model.settings.watch.quickReplies.count < limit {
                    TextField("Add a reply", text: $draft)
                        .focused($adding)
                        .submitLabel(.done)
                        .onSubmit(add)
                }
            } footer: {
                WatchSyncFooter(note: "Offered on the watch when you decline a call. iOS doesn't let apps send texts on their own, so replies are noted rather than sent.")
            }
        }
        .navigationTitle("Quick Replies")
        .toolbar { if !model.settings.watch.quickReplies.isEmpty { EditButton() } }
    }

    private func add() {
        let text = draft.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        model.settings.watch.quickReplies.append(text)
        draft = ""
        adding = true
    }
}
