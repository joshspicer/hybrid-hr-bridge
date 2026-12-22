import Foundation
import FossilKit

/// Watch settings save themselves: an edit is pushed to the watch about a second later (edits in a
/// row are coalesced), or queued and pushed on the next connection. No "Save to watch" buttons.
///
/// Two groups, matching how the watch stores them:
/// * **configuration** (encrypted put to 0x0800, `ConfigurationPutRequest`): step goal, vibration,
///   units, inactivity reminder, workout detection;
/// * **preferences** (separate file puts): buttons, quick replies, notification filters/icons.
extension AppModel {
    enum WatchSettingsGroup: String, Codable, CaseIterable { case configuration, preferences }

    /// Called from `settings.didSet`.
    func watchSettingsDidChange(from old: AppSettings) {
        var changed: Set<WatchSettingsGroup> = []
        if settings.stepGoal != old.stepGoal || settings.vibrationStrength != old.vibrationStrength
            || settings.inactivity != old.inactivity || settings.fitness != old.fitness
            || settings.watch.imperialUnits != old.watch.imperialUnits {
            changed.insert(.configuration)
        }
        if settings.watch.buttons != old.watch.buttons || settings.watch.quickReplies != old.watch.quickReplies
            || settings.watch.notificationApps != old.watch.notificationApps || settings.buttonShortcuts != old.buttonShortcuts {
            changed.insert(.preferences)
        }
        guard !changed.isEmpty else { return }
        log.info("Settings", "watch settings changed: \(changed.map(\.rawValue).sorted().joined(separator: ", "))")
        if !settings.pendingWatchSettings.isSuperset(of: changed) { settings.pendingWatchSettings.formUnion(changed) }
        settingsSyncTask?.cancel()
        settingsSyncTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.syncWatchSettings()
        }
    }

    /// The app's vibration setting wins: it is sent when the watch's differs or couldn't be read, so the
    /// watch always matches what the app shows. Then sends whatever was edited while disconnected.
    func syncWatchSettingsOnConnect() async {
        let vibration = Self.watchVibration(settings)
        if config?.vibrationStrength != vibration, !settings.pendingWatchSettings.contains(.configuration) {
            log.info("Settings", "watch vibration is \(config?.vibrationStrength.map(String.init) ?? "unknown"), sending \(vibration)")
            await perform("Saving to watch", quiet: true, banner: false) { try await $0.setVibrationStrength(vibration) }
        }
        await syncWatchSettings()
    }

    /// Pushes queued settings groups. Returns false if anything is still pending.
    @discardableResult
    func syncWatchSettings() async -> Bool {
        let pending = settings.pendingWatchSettings
        guard !pending.isEmpty else { return true }
        guard isConnected else {
            log.info("Settings", "watch not connected — \(pending.count) settings group(s) queued")
            return false
        }
        let snapshot = settings
        var done: Set<WatchSettingsGroup> = []
        if pending.contains(.configuration), authenticated {
            let ok: Void? = await perform("Saving to watch", quiet: true, banner: false) { w in
                try await w.writeConfiguration(Self.configurationItems(snapshot))
            }
            if ok != nil { done.insert(.configuration) }
        }
        if pending.contains(.preferences) {
            let prefs = snapshot.watch
            let shortcutCopies = shortcutAppPlan(snapshot)
            let ok: Void? = await perform("Saving to watch", quiet: true, banner: false) { w in
                await w.setPreferences(prefs)
                try await Self.prepareShortcutApps(shortcutCopies, on: w) // before buttons: only installed apps are bound
                try await w.pushNotificationConfiguration()
                try await w.pushQuickReplies()
                try await w.pushButtons()
            }
            if ok != nil {
                done.insert(.preferences)
                if let build = shortcutCopies.build { settings.shortcutAppBuild = build }
                if !shortcutCopies.copies.isEmpty { await refreshState() } // shows newly installed copies
            }
        }
        // Only clear what was sent and hasn't been edited again since.
        let unchanged = done.filter { group in
            switch group {
            case .configuration: Self.configurationItems(snapshot) == Self.configurationItems(settings)
            case .preferences: snapshot.watch == settings.watch && snapshot.buttonShortcuts == settings.buttonShortcuts
            }
        }
        if !unchanged.isEmpty { settings.pendingWatchSettings.subtract(unchanged) }
        lastSettingsSync = done.isEmpty ? lastSettingsSync : Date()
        if done.count < pending.count {
            log.warning("Settings", "couldn't save \(pending.subtracting(done).map(\.rawValue).sorted()) — will retry on next connection")
        } else {
            log.info("Settings", "saved to watch: \(done.map(\.rawValue).sorted().joined(separator: ", "))")
        }
        return settings.pendingWatchSettings.isEmpty
    }

    /// GB FossilHRWatchAdapter: "Seems 0,50,75,100 are working"; anything else becomes 75.
    nonisolated static func watchVibration(_ s: AppSettings) -> Int {
        [0, 50, 75, 100].contains(s.vibrationStrength) ? s.vibrationStrength : 75
    }

    nonisolated static func configurationItems(_ s: AppSettings) -> [ConfigItem] {
        [
            .dailyStepGoal(Int32(s.stepGoal)),
            .vibrationStrength(UInt8(watchVibration(s))),
            .inactivityWarning(s.inactivity),
            .fitness(s.fitness),
            .units(imperial: s.watch.imperialUnits),
        ]
    }

    /// One line for the footer under watch settings.
    var watchSettingsStatus: (text: String, pending: Bool) {
        if !settings.pendingWatchSettings.isEmpty || settings.alarmsPendingSync {
            return (isConnected ? "Saving to your watch…" : "Changes will be sent when your watch connects.", true)
        }
        return ("Changes save to your watch automatically.", false)
    }
}
