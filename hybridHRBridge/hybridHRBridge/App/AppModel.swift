import Foundation
import Observation
import FossilKit
import FossilBLE
import FossilSimulator
import AppIntents

/// App-wide state. Owns the Bluetooth central, the current `HybridHRWatch` session, and phone-side services.
/// Demo Mode swaps the Bluetooth transport for `SimulatedWatch`, so every screen works in the iOS Simulator.
@MainActor
@Observable
final class AppModel {
    enum Link: Equatable {
        case idle
        case connecting(String)
        case connected
        case reconnecting(attempt: Int)
        case failed(String)
    }

    struct Toast: Identifiable, Equatable {
        let id = UUID()
        let message: String
        let isError: Bool
    }

    /// Shared with App Intents (Siri / Shortcuts), which run in the same process as the UI.
    static let shared = AppModel()

    var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            settings.save()
            if settings.alarms != oldValue.alarms { alarmsDidChange(from: oldValue.alarms) }
            watchSettingsDidChange(from: oldValue)
            if settings.alarms != oldValue.alarms || settings.phoneBackupAlarms != oldValue.phoneBackupAlarms
                || settings.phoneBackupDelays != oldValue.phoneBackupDelays {
                PhoneBackupAlarms.reconcile(settings.alarms, backups: settings.phoneBackupAlarms, delays: settings.phoneBackupDelays)
            }
        }
    }
    var link: Link = .idle
    var phase: WatchPhase = .disconnected
    var identity: WatchIdentity?
    var authenticated = false
    var bluetoothProblem: String? // why Bluetooth can't be used, while it can't: reconnecting would hide it otherwise
    var apps: [InstalledApp] = []
    var config: WatchConfiguration?
    var battery: Int?
    var heartRate: Int?
    /// Whether the watch should stream heart rate now (see updateLiveHeartRate).
    var liveHeartRateWanted = false
    var heartRateOnScreen = false
    /// The user asked for a live reading (tap on the dashboard); ends by itself (AppModel+Lifecycle).
    var liveHeartRateRequested = false
    @ObservationIgnored var liveHeartRateStop: Task<Void, Never>?
    @ObservationIgnored var zeroHeartRates = 0
    /// The last airport weather fetch's error, for the settings screen (AppModel+Aviation).
    var aviationError: String?
    @ObservationIgnored var aviationPolling: Task<Void, Never>?
    var appActive = false
    /// Label of the operation in progress (shown as a progress banner).
    var busy: String?
    var uploadProgress: Double?
    var toast: Toast?
    var recentEvents: [String] = []
    /// The iPhone backup alarm the app is showing in front: ringing, or counting down (ringsAt set).
    struct RingingAlarm: Equatable, Identifiable { let id: UUID; let title: String; var ringsAt: String? = nil }
    var ringingPhoneAlarm: RingingAlarm?
    /// Notifications this app put on the watch this session (sendTestNotification, sendNotification), to clear them.
    var sentNotificationIDs: [UInt32] = []
    var notificationsShared: Bool? // iOS shares notifications with the watch (ANCS); nil = unknown. See BLECentral.connectOptions
    var activityRevision = 0

    let activity = ActivityStore()
    let services: PhoneServices
    private(set) var watch: HybridHRWatch?
    private(set) var simulator: SimulatedWatch?
    @ObservationIgnored private var central: BLECentral?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored var reconnectTask: Task<Void, Never>?
    @ObservationIgnored var alarmSyncTask: Task<Void, Never>?
    @ObservationIgnored var settingsSyncTask: Task<Void, Never>?
    @ObservationIgnored var calendarPushTask: Task<Void, Never>?
    /// Last status sent to the At a Glance face (AppModel+WatchFace), to send only changes.
    @ObservationIgnored var lastFaceStatus = ""
    @ObservationIgnored var lastAlarmLogEntry: AlarmLogEntry?
    var lastSettingsSync: Date?
    @ObservationIgnored private var userDisconnected = false
    @ObservationIgnored private(set) var bleTransport: BLETransport?
    /// Connection history for diagnostics.
    private(set) var connectedSince: Date?
    private(set) var connectCount = 0
    private(set) var dropCount = 0
    private(set) var lastDropReason: String?
    var rssi: Int?

    var isConnected: Bool { link == .connected }
    var isDemo: Bool { settings.knownWatch?.isDemo == true }

    init() {
        settings = AppSettings.load()
        services = PhoneServices()
        services.model = self
        // `-demoMode YES` launches straight into Demo Mode (UI tests, screenshots).
        if UserDefaults.standard.bool(forKey: "demoMode"), settings.knownWatch == nil {
            settings.knownWatch = .demo
        }
        // `-devServerToken X` turns the dev server on with a known token (automation).
        if let token = UserDefaults.standard.string(forKey: "devServerToken"), !token.isEmpty {
            settings.devServerEnabled = true
            settings.devServerToken = token
        }
        if let known = settings.knownWatch, settings.autoReconnect {
            Task { await connect(known) }
        }
        services.applySettings()
        MetricKitCollector.shared.start()
        PhoneBackupAlarms.start()
        observeSystemConditions()
        observeFaceSources()
    }

    // MARK: Bluetooth

    /// Created lazily: instantiating CBCentralManager triggers the Bluetooth permission prompt.
    func bluetooth() -> BLECentral {
        if let central { return central }
        let c = BLECentral(restoreIdentifier: "com.joshspicer.hybridHRBridge.central")
        c.onDisconnect = { [weak self] id, error in
            Task { @MainActor [weak self] in self?.linkDropped(id, error) }
        }
        c.onANCSAuthorization = { [weak self] _, shared in Task { @MainActor [weak self] in self?.notificationsShared = shared } }
        c.onPoweredOn = { [weak self] in Task { @MainActor [weak self] in self?.bluetoothCameBack() } }
        central = c
        return c
    }

    // MARK: Connection

    /// Remembers the watch (and its key) and connects.
    func pair(_ watch: KnownWatch, key: Data?) async {
        if !watch.isDemo { KeyStore.set(key, for: watch.id) }
        settings.knownWatch = watch
        await connect(watch)
    }

    /// User-initiated connect: stops any reconnect loop, tries once, and falls back to auto-reconnect.
    func connect(_ known: KnownWatch) async {
        userDisconnected = false
        reconnectTask?.cancel()
        reconnectTask = nil
        if await attemptConnect(known, waitForWatch: false) == false { scheduleReconnect(known) }
    }

    /// One connection attempt. `waitForWatch` leaves the BLE connect pending until the watch is in
    /// range (no timeout) — what iOS recommends for reconnection, and it works while suspended.
    private func attemptConnect(_ known: KnownWatch, waitForWatch: Bool) async -> Bool {
        await teardown()
        link = .connecting(known.name)
        let started = Date()
        log.info("App", "connecting to \(known.name)\(known.isDemo ? " (demo)" : "")\(waitForWatch ? " — waiting until it is in range" : "")")
        do {
            let transport: WatchTransport
            let key: Data?
            if known.isDemo {
                let sim = SimulatedWatch(latency: 0.001)
                simulator = sim
                transport = sim
                key = SimulatedWatch.demoKey
            } else {
                let ble = try await bluetooth().connect(known.id, timeout: waitForWatch ? nil : 25)
                bleTransport = ble
                transport = ble
                key = KeyStore.key(for: known.id)
                if key == nil { log.warning("App", "no key stored for this watch — connecting unauthenticated") }
            }
            let w = HybridHRWatch(transport: transport, secretKey: key, preferences: settings.watch)
            watch = w
            observe(w)
            await w.setWeatherProvider { [services] in await services.weather.currentReport() }
            try await w.connect()
            link = .connected
            connectedSince = Date()
            connectCount += 1
            await refreshState()
            log.info("App", String(format: "connected to %@ in %.1fs (authenticated: %@, connection #%d)",
                                   known.name, Date().timeIntervalSince(started), authenticated ? "yes" : "no", connectCount))
            Task { rssi = await bleTransport?.readRSSI() }
            await afterConnect()
            return true
        } catch {
            log.error("App", String(format: "connection attempt failed after %.1fs: %@", Date().timeIntervalSince(started), error.localizedDescription))
            await teardown()
            if case BLEError.bluetoothUnavailable = error { bluetoothProblem = error.localizedDescription }
            // Don't leave a half-initialised BLE link up (the watch only talks to one phone).
            if !known.isDemo { central?.disconnect(known.id) }
            link = .failed(error.localizedDescription)
            return false
        }
    }

    func disconnect() async {
        userDisconnected = true
        reconnectTask?.cancel()
        reconnectTask = nil
        log.info("App", "disconnect requested by user")
        if let known = settings.knownWatch, !known.isDemo { central?.disconnect(known.id) }
        await teardown()
        link = .idle
    }

    /// Forget the paired watch (and its key).
    func forget() async {
        await disconnect()
        if let known = settings.knownWatch, !known.isDemo { KeyStore.set(nil, for: known.id) }
        settings.knownWatch = nil
        identity = nil; apps = []; config = nil; battery = nil
    }

    private func teardown() async {
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        if let watch { await watch.disconnect() }
        if let simulator { await simulator.disconnect() }
        watch = nil
        simulator = nil
        bleTransport = nil
        connectedSince = nil
        phase = .disconnected
        heartRate = nil
        lastFaceStatus = "" // the watch may restart before the next connection: send the face status again
    }

    private func linkDropped(_ id: UUID, _ error: Error?) {
        // Only unexpected drops of an established link start reconnection; failures during an
        // attempt are handled by the attempt itself.
        guard let known = settings.knownWatch, known.id == id, !userDisconnected, link == .connected else { return }
        dropCount += 1
        lastDropReason = error?.localizedDescription ?? "no reason given"
        let uptime = connectedSince.map { Int(Date().timeIntervalSince($0)) } ?? 0
        log.warning("App", "watch disconnected after \(uptime)s: \(lastDropReason!) (drop #\(dropCount))")
        Task {
            await watch?.linkLost()
            await teardown()
            scheduleReconnect(known)
        }
    }

    /// Reconnect loop: one quick retry, then a pending connect that waits for the watch to come
    /// back in range. Errors (e.g. Bluetooth off) back off exponentially up to a minute.
    func scheduleReconnect(_ known: KnownWatch) {
        guard settings.autoReconnect, !userDisconnected, !known.isDemo, reconnectTask == nil else { return }
        reconnectTask = Task { [weak self] in
            var delay: UInt64 = 2
            for attempt in 1... {
                guard let self, !Task.isCancelled, !self.userDisconnected else { return }
                self.link = .reconnecting(attempt: attempt)
                log.info("App", "reconnect attempt \(attempt) in \(delay)s")
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                guard !Task.isCancelled, !self.userDisconnected else { return }
                if await self.attemptConnect(known, waitForWatch: attempt >= 2) {
                    self.reconnectTask = nil
                    return
                }
                delay = min(60, delay * 2)
            }
        }
    }

    private func observe(_ w: HybridHRWatch) {
        tasks.append(Task { [weak self] in
            for await p in w.phases { self?.phase = p }
        })
        tasks.append(Task { [weak self] in
            for await e in w.events { await self?.handle(e) }
        })
    }

    /// Pulls state from the watch actor into observable properties.
    func refreshState() async {
        guard let w = watch else { return }
        identity = await w.identity
        authenticated = await w.authenticated
        apps = await w.installedApps
        if !apps.isEmpty, settings.knownApps != apps.map(\.name) {
            settings.knownApps = apps.map(\.name)
            HybridHRShortcuts.updateAppShortcutParameters() // "Open <app> on my watch" phrases
        }
        config = await w.configuration
        if let b = config?.battery?.percentage { battery = b } else { battery = try? await w.readBattery() }
    }

    /// Re-reads ANCS sharing: after authenticating (the link is encrypted by then) and on the Notifications screen.
    func refreshNotificationsShared() { notificationsShared = settings.knownWatch.flatMap { $0.isDemo ? nil : central?.ancsAuthorized($0.id) } }

    private func afterConnect() async {
        refreshNotificationsShared()
        guard authenticated else {
            show("Connected without authentication — set the watch key for activity, time and settings.", error: true)
            return
        }
        expireOneShotAlarms()
        if !apps.isEmpty, !apps.contains(where: { InstalledApp.knownStockVersions[$0.name] != nil }) {
            log.warning("Apps", "the watch has none of its built-in apps (main menu, notifications…); only the official app reinstalls them")
        }
        let buttons = settings.watch.buttons.fillingDeadDefaults(installed: Set(apps.map(\.name)))
        if buttons != settings.watch.buttons {
            log.info("Buttons", "default buttons for apps the watch doesn't have now open the notification panel / main menu")
            settings.watch.buttons = buttons // sent to the watch with the other watch settings
        }
        if liveHeartRateWanted { await watch?.setLiveHeartRate(true) } // subscriptions reset on reconnect
        if settings.alarmsPendingSync { await syncAlarms(quiet: true) } else { await checkWatchAlarms() }
        await syncWatchSettingsOnConnect()
        if settings.fetchActivityOnConnect { await fetchActivity(quiet: true) }
        if settings.weatherEnabled { await sendWeather(quiet: true) }
        await updateFaceIfOutdated() // before the calendar, which the reinstalled face needs again
        await updateShortcutAppsIfOutdated()
        if faceInstalled { await refreshAviationWeather() } // sends the face status too (if due)
        if settings.calendarEnabled { await services.calendar.push(quiet: true) }
        await updateWatchFace()
        if apps.contains(where: { $0.name == "commuteApp" }), !settings.commuteDestinations.isEmpty {
            try? await watch?.setCommuteDestinations(settings.commuteDestinations)
        }
    }

    // MARK: Events from the watch

    private func handle(_ event: WatchEvent) async {
        switch event {
        case .heartRate(let bpm): heartRateReading(bpm)
        case .battery(let pct): battery = pct; await updateWatchFace() // the face's low-battery icon
        case .heartbeat: break
        case .music(let cmd): services.music.handle(cmd)
        case .request(let req):
            if case .ringMyPhone(let on) = req.kind { services.findPhone.set(ringing: on) }
            if case .commute(let dest, let action) = req.kind, action != "stop" {
                try? await watch?.sendCommuteMessage("No route for \(dest) yet", finished: true)
            }
            remember("request: \(req.rawJSON)")
            await answerAppRequest(req)
        case .buttonPress(let button, _): remember("button \(button) pressed")
        case .call(let accept): remember(accept ? "call accepted on watch" : "call rejected on watch")
        case .quickReply(_, let choice):
            let text = settings.watch.quickReplies.indices.contains(Int(choice)) ? settings.watch.quickReplies[Int(choice)] : "#\(choice)"
            remember("quick reply chosen: \(text) (iOS can't send it automatically)")
        case .dismissNotification(let id): remember("notification \(id) dismissed on watch")
        case .multiButtonPress(let action): remember("multi-press \(action)")
        case .watchReply, .backgroundSync: break // logged by the trace; nothing to do
        case .alarmLog(let entries):
            // The watch resends its whole log, also after it restarts: only an entry that is new and from
            // the last hour is news.
            if let e = entries.last, e != lastAlarmLogEntry, e.time > Date().addingTimeInterval(-3600) {
                lastAlarmLogEntry = e
                let time = String(format: "%d:%02d", e.hour, e.minute)
                remember(e.state == .ringing ? "watch alarm \(time) ringing" : e.state == .stopped ? "watch alarm \(time) stopped" : "watch alarm \(time): \(e.state)")
            }
            expireOneShotAlarms() // a one-shot that just rang shows as off right away
        case .unknown(let c, let d): remember("unknown \(c): \(d.hex)")
        }
    }

    func remember(_ line: String) {
        recentEvents.insert("\(Date().formatted(date: .omitted, time: .standard))  \(line)", at: 0)
        if recentEvents.count > 50 { recentEvents.removeLast() }
        log.debug("Event", line) // the protocol trace already logs each event at info
    }

    // MARK: UI helpers

    func show(_ message: String, error: Bool = false) {
        toast = Toast(message: message, isError: error)
        let id = toast?.id
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(error ? 8 : 4)) // errors take longer to read; a tap dismisses either
            if self?.toast?.id == id { self?.toast = nil }
        }
    }

    /// Runs a watch operation with a busy banner and error toast.
    /// `banner: false` for background saves the user didn't explicitly start.
    @discardableResult
    func perform<T>(_ label: String, quiet: Bool = false, banner: Bool = true, _ body: (HybridHRWatch) async throws -> T) async -> T? {
        guard let w = watch, isConnected else {
            if !quiet { show("Not connected to a watch", error: true) }
            return nil
        }
        if banner { busy = label }
        defer { if banner { busy = nil } }
        do {
            let result = try await body(w)
            return result
        } catch {
            log.error("App", "\(label) failed: \(error.localizedDescription)")
            if !quiet { show("\(label) failed: \(error.localizedDescription)", error: true) }
            return nil
        }
    }
}
