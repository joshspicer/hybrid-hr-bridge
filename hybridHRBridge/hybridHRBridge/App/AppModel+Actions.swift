import Foundation
import FossilKit

/// Feature actions used by the views and the developer server.
extension AppModel {
    // MARK: Sync

    func syncTime(quiet: Bool = false) async {
        let ok: Void? = await perform("Set time", quiet: quiet, banner: !quiet) { try await $0.syncTime() }
        if ok != nil, !quiet { show("Time synced") }
    }

    func refreshConfiguration() async {
        await perform("Read settings") { try await $0.readConfiguration() }
        await refreshState()
        await refreshFaceData(reason: "pull to refresh")
    }

    func fetchActivity(quiet: Bool = false) async {
        let result = await perform("Sync activity", quiet: quiet) { try await $0.fetchActivity() }
        guard let outcome = result else { return }
        lastActivitySync = Date()
        if let synced = outcome {
            let file = synced.file
            saveRawActivity(synced.raw)
            activity.merge(file)
            activityRevision += 1
            if settings.healthEnabled {
                await services.health.save(samples: file.samples, workouts: file.workouts, identity: identity)
            }
            if !quiet { show("Synced \(file.samples.count) minutes of activity") }
        } else if !quiet {
            show("No new activity on the watch")
        }
        // Steps and battery come from the configuration file. Connecting reads it a moment before the
        // first activity sync, and reading the activity file doesn't change it, so skip a fresh copy.
        if let read = await watch?.configurationReadAt, Date().timeIntervalSince(read) < 60 {
            await refreshState()
        } else {
            await refreshConfiguration()
        }
    }

    /// Keeps the encrypted-then-decrypted activity file in Documents/activity-raw (visible in the Files app)
    /// so parser issues on real watches can be reproduced offline.
    private func saveRawActivity(_ raw: Data) {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("activity-raw")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = "activity-\(Int(Date().timeIntervalSince1970)).bin"
        try? raw.write(to: dir.appendingPathComponent(name))
        log.info("Activity", "saved raw activity file \(name) (\(raw.count) bytes)")
    }

    func findWatch() async {
        busy = "Vibrating watch — press any button on it"
        defer { busy = nil }
        let pressed = await perform("Find watch") { try await $0.findWatch() }
        if pressed == true { show("Found it!") }
    }

    // MARK: Apps

    func refreshApps() async {
        await perform("Refresh apps") { try await $0.refreshApps() }
        await refreshState()
        await refreshFaceData(reason: "pull to refresh")
    }

    /// Installs a .wapp. Returns a status line (used by the dev server too).
    @discardableResult
    func install(_ data: Data) async throws -> String {
        let wapp = try WappFile(data: data)
        guard let w = watch, isConnected else { throw FossilError.notConnected }
        busy = "Installing \(wapp.displayTitle)"
        uploadProgress = 0
        defer { busy = nil; uploadProgress = nil }
        try await BackgroundWork.continued("Installing \(wapp.displayTitle)", subtitle: "on your watch") { report in
            try await w.install(data) { [weak self] sent, total in
                let fraction = Double(sent) / Double(max(total, 1))
                report(fraction)
                Task { @MainActor in self?.uploadProgress = fraction }
            }
        }
        await refreshState()
        let line = "Installed \(wapp.identifier) \(wapp.version) (\(data.count) bytes)"
        show(line)
        log.info("Apps", line)
        return line
    }

    func installFile(at url: URL) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            try await install(try Data(contentsOf: url))
        } catch {
            show("Install failed: \(error.localizedDescription)", error: true)
        }
    }

    func uninstall(_ app: InstalledApp) async {
        await perform("Uninstall \(app.name)") { try await $0.uninstall(app.name) }
        await refreshState()
    }

    func activate(_ app: InstalledApp) async {
        if await perform("Activate \(app.name)", { try await $0.activateWatchface(app.name) }) != nil {
            settings.selectedWatchface = app.name
            show("\(WatchAppName.display(app.name)) is now the watchface")
            // A face starts from its defaults when selected: give ours their data straight away.
            if WatchFace.isOurs(app.name) { await refreshFaceData(reason: "selected \(app.name)") }
        }
    }

    func start(_ app: InstalledApp) async {
        await perform("Open \(app.name)") { try await $0.startApp(app.name) }
    }

    func downloadApp(_ app: InstalledApp) async -> URL? {
        guard let data = await perform("Download \(app.name)", { try await $0.downloadFile(app.handle) }) else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(app.name).wapp")
        try? data.write(to: url)
        return url
    }

    // MARK: Settings pushed to the watch

    func pushWatchPreferences() async {
        let prefs = settings.watch
        await perform("Update watch") { w in
            await w.setPreferences(prefs)
            try await w.pushNotificationConfiguration()
            try await w.pushQuickReplies()
            try await w.pushButtons()
        }
        show("Watch updated")
    }

    func applyFitnessSettings() async {
        let s = settings
        let ok: Void? = await perform("Save settings") { w in
            try await w.writeConfiguration([
                .dailyStepGoal(Int32(s.stepGoal)),
                .vibrationStrength(UInt8(clamping: [0, 50, 75, 100].contains(s.vibrationStrength) ? s.vibrationStrength : 75)),
                .inactivityWarning(s.inactivity),
                .fitness(s.fitness),
                .units(imperial: s.watch.imperialUnits),
            ])
        }
        if ok != nil { show("Settings saved to watch") }
    }

    func pushAlarms() async {
        let alarms = settings.alarms
        if await perform("Set alarms", { try await $0.setAlarms(alarms) }) != nil { show("Alarms updated") }
    }

    func sendTestNotification() async {
        let id = UInt32.random(in: 1...UInt32.max)
        if await perform("Test notification", {
            try await $0.showNotification(appIdentifier: "generic", sender: "Hybrid HR Bridge",
                                          message: "Notifications are working 🎉", id: id)
        }) != nil { sentNotificationIDs.append(id) }
    }

    func sendNotification(app: String, sender: String, message: String) async throws {
        guard let w = watch, isConnected else { throw FossilError.notConnected }
        let id = UInt32.random(in: 1...UInt32.max)
        try await w.showNotification(appIdentifier: app, sender: sender, message: message, id: id)
        sentNotificationIDs.append(id)
    }

    /// Removes the notifications this app sent (DismissTextNotificationRequest, one per id).
    func clearSentNotifications() async {
        let ids = sentNotificationIDs
        if await perform("Clear notifications", { w -> Bool in
            for id in ids { try await w.dismissNotification(id: id) }
            return true
        }) != nil {
            sentNotificationIDs.removeAll { ids.contains($0) }
            show("Cleared \(ids.count) notification\(ids.count == 1 ? "" : "s")")
        }
    }

    func sendWeather(quiet: Bool = false) async {
        guard let report = await services.weather.currentReport(refresh: true) else {
            if !quiet { show("Weather unavailable — allow location access", error: true) }
            return
        }
        if await perform("Send weather", quiet: quiet, { try await $0.sendWeather(report) }) != nil, !quiet {
            show("Sent weather for \(report.location)")
        }
        await updateWatchFace() // rain icon
    }

    // MARK: Developer

    func sendJSON(_ text: String) async throws {
        guard let w = watch, isConnected else { throw FossilError.notConnected }
        guard (try? JSONSerialization.jsonObject(with: Data(text.utf8))) != nil else {
            throw FossilError.invalidFile("not valid JSON")
        }
        try await w.sendJSON(string: text)
    }

    func download(handle: UInt16) async -> URL? {
        let h = WatchFileHandle(handle)
        guard let data = await perform("Download \(h)", { try await $0.downloadFile(h) }) else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(String(format: "file_%04X.bin", handle))
        try? data.write(to: url)
        return url
    }

    /// Link health for diagnostics (counters come from FossilKit's TracingTransport).
    var linkSummary: [String: Any] {
        var l: [String: Any] = ["connections": connectCount, "drops": dropCount]
        if let since = connectedSince { l["connectedForSeconds"] = Int(Date().timeIntervalSince(since)) }
        if let r = lastDropReason { l["lastDropReason"] = r }
        if let rssi { l["rssi"] = rssi }
        if let s = watch?.linkStats {
            l["packetsSent"] = s.packetsSent; l["packetsReceived"] = s.packetsReceived
            l["bytesSent"] = s.bytesSent; l["bytesReceived"] = s.bytesReceived
            l["requestsOK"] = s.requestsOK; l["requestsFailed"] = s.requestsFailed
            if let e = s.lastError { l["lastRequestError"] = e }
        }
        return l
    }

    /// Summary used by log export and the dev server.
    var statusSummary: [String: Any] {
        var s: [String: Any] = ["connected": isConnected, "authenticated": authenticated, "demo": isDemo,
                                "phase": "\(phase)"]
        if let id = identity {
            s["watch"] = ["model": id.modelName, "modelNumber": id.modelNumber, "firmware": id.firmware.raw,
                          "serial": id.serialNumber]
        }
        s["battery"] = battery ?? -1
        s["apps"] = apps.map { ["name": $0.name, "version": $0.version] }
        return s
    }
}
