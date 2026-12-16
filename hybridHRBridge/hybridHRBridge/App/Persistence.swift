import Foundation
import Security
import FossilKit

/// The watch the app pairs with.
struct KnownWatch: Codable, Equatable, Identifiable {
    var id: UUID          // CoreBluetooth identifier, or a fixed UUID for the demo watch
    var name: String
    var isDemo = false

    static let demoID = UUID(uuidString: "00000000-0000-0000-0000-00000000D3E0")!
    static let demo = KnownWatch(id: demoID, name: "Demo Hybrid HR", isDemo: true)
}

struct AviationSettings: Codable, Equatable {
    var enabled = true
    var airport = "KPAE"
    /// How often to check for a new report. At a Glance asks at this interval (its ask wakes the app in the
    /// background); the polling loop also checks it while the app is open.
    var refreshMinutes = 10
    static let refreshChoices = [5, 10, 15, 30, 60, 120]
}

/// Phone-side preferences (watch-side ones live in `WatchPreferences`).
struct AppSettings: Codable, Equatable {
    var watch = WatchPreferences()
    var knownWatch: KnownWatch?
    var autoReconnect = true
    var fetchActivityOnConnect = true
    var stepGoal = 10_000
    var vibrationStrength = 75
    var inactivity = InactivityWarning()
    var fitness = FitnessRecognition()
    var alarms: [WatchAlarm] = []
    /// The alarm list changed while the watch was unreachable; pushed on the next connection.
    var alarmsPendingSync = false
    /// Watch settings edited while the watch was unreachable; pushed on the next connection.
    var pendingWatchSettings: Set<AppModel.WatchSettingsGroup> = []
    /// Save synced activity to Apple Health.
    var healthEnabled = false
    /// Alarms that also ring this iPhone via AlarmKit (iOS 26+), as a backup to the watch's vibration.
    var phoneBackupAlarms: Set<UUID> = []
    /// Minutes the iPhone waits after the watch alarm before ringing, by alarm id (uuidString). Missing:
    /// PhoneBackupAlarms.defaultDelay; 0 rings both at once.
    var phoneBackupDelays: [String: Int] = [:]
    /// Installed apps as of the last connection, for Shortcuts pickers while disconnected.
    var knownApps: [String] = []
    var weatherEnabled = false
    var weatherUseFahrenheit = Locale.current.measurementSystem == .us
    var musicBridgeEnabled = false
    var callAlertsEnabled = false
    var calendarEnabled = false
    /// Airport weather on the At a Glance face (AppModel+Aviation).
    var aviation = AviationSettings()
    /// The last report fetched, kept so the face can be sent it again after a relaunch.
    var aviationReport: AviationReport?
    /// The airport's runways, fetched once per airport, for the crosswind.
    var aviationRunways: AirportRunways?
    var devServerEnabled = false
    var devServerPort: UInt16 = 8080
    var devServerToken = AppSettings.randomToken()
    var commuteDestinations: [String] = ["Home", "Work"]
    /// A Focus with this app's Focus filter is on (FocusFilter.swift); shown as a moon on the watchface.
    var focusActive = false
    /// The Focus filter has run at least once, so one is set up (shown in Settings ▸ Permissions).
    var focusFilterSeen = false
    /// Shortcut name per button slot ("1"…"6", see ShortcutButtons). String keys keep the stored JSON an object.
    var buttonShortcuts: [String: String] = [:]
    /// Fingerprint of the bundled shortcut watch app last installed, so an app update reinstalls the copies.
    var shortcutAppBuild = ""
    /// Build of each At a Glance design last installed by this app, by identifier (WatchFace.build(of:)).
    var faceBuilds: [String: String] = [:]
    /// The At a Glance face's second time zone (a TimeZone identifier; "" = UTC) and an optional
    /// three-letter label for it (SecondZone).
    var secondZone = ""
    var secondZoneLabel = ""
    /// The watchface this app last selected (the watch doesn't report it; changing it on the watch isn't seen).
    var selectedWatchface = ""

    static func randomToken() -> String {
        let chars = Array("abcdefghjkmnpqrstuvwxyz23456789")
        return String((0..<10).map { _ in chars.randomElement()! })
    }

    private static let key = "settings.v1"

    static func load() -> AppSettings {
        guard let data = UserDefaults.standard.data(forKey: key) else { return AppSettings() }
        if let s = decode(data) { return s }
        log.error("Settings", "stored settings unreadable (\(data.count) bytes) — using defaults")
        return AppSettings()
    }

    /// Decodes stored settings on top of the defaults, so settings saved by an older build (missing
    /// newer keys, at any depth) still load instead of resetting everything — including the paired watch.
    static func decode(_ data: Data) -> AppSettings? {
        guard let stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let defaults = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings())) as? [String: Any],
              let merged = try? JSONSerialization.data(withJSONObject: merge(defaults, stored)) else { return nil }
        return try? JSONDecoder().decode(AppSettings.self, from: merged)
    }

    private static func merge(_ base: [String: Any], _ over: [String: Any]) -> [String: Any] {
        var out = base
        for (k, v) in over {
            if let b = base[k] as? [String: Any], let o = v as? [String: Any] { out[k] = merge(b, o) } else { out[k] = v }
        }
        return out
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}

/// Watch secret keys, stored per watch in the Keychain (never in UserDefaults or logs).
enum KeyStore {
    private static let service = "com.joshspicer.hybridHRBridge.watchkey"

    static func key(for watch: UUID) -> Data? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: watch.uuidString, kSecReturnData as String: true]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    static func set(_ key: Data?, for watch: UUID) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: watch.uuidString]
        SecItemDelete(base as CFDictionary)
        guard let key else { return }
        var add = base
        add[kSecValueData as String] = key
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock // background reconnects
        SecItemAdd(add as CFDictionary, nil)
    }

    /// Accepts "0x…", spaces, colons; must be 16 bytes (Gadgetbridge's getSecretKey rules).
    /// Also accepts the `secretKey` the Fossil/Skagen server returns
    /// (`GET /v3/users/me/devices/<serial>/secret-key`): base64 of 32 bytes, of which the watch key
    /// is the first 16 (checked against a real watch's hex key). Stray quotes/backticks from copying are ignored.
    static func parse(_ text: String) -> Data? {
        let s = text.filter { !"`\"'".contains($0) }.trimmingCharacters(in: .whitespacesAndNewlines)
        if let d = Data(hexString: s) { return d.count == 16 ? d : nil }
        if let d = Data(base64Encoded: s), d.count == 32 { return d.prefix(16) }
        return nil
    }
}

/// Minute-level activity history, persisted as one JSON file per day in Application Support.
@MainActor
final class ActivityStore {
    struct DaySummary: Identifiable {
        var day: Date
        var steps: Int
        var calories: Int
        var activeMinutes: Int
        var restingHR: Int?
        var averageHR: Int?
        var id: Date { day }
    }

    private let dir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let d = base.appendingPathComponent("activity", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    private var cache: [String: [ActivitySample]] = [:]
    /// Workouts from every sync, newest first (saved in workouts.json; the watch sends each one once).
    private(set) lazy var workouts: [WorkoutSummary] =
        (try? JSONDecoder().decode([WorkoutSummary].self, from: Data(contentsOf: dir.appendingPathComponent("workouts.json")))) ?? []
    private let calendar = Calendar.current

    private func key(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    /// The most recent synced minute with a heart rate (today or yesterday).
    func latestHeartRate() -> (bpm: Int, at: Date)? {
        for day in [Date(), Date().addingTimeInterval(-86_400)] {
            if let s = samples(on: day).last(where: { $0.heartRate > 0 }) { return (s.heartRate, s.date) }
        }
        return nil
    }

    func samples(on day: Date) -> [ActivitySample] {
        let k = key(day)
        if let cached = cache[k] { return cached }
        let url = dir.appendingPathComponent("\(k).json")
        let loaded = (try? JSONDecoder().decode([ActivitySample].self, from: Data(contentsOf: url))) ?? []
        cache[k] = loaded
        return loaded
    }

    /// Merges new samples (deduplicated by timestamp) and saves the affected days.
    func merge(_ file: ActivityFile) {
        let byDay = Dictionary(grouping: file.samples) { key($0.date) }
        for (k, new) in byDay {
            guard let day = new.first?.date else { continue }
            var merged = Dictionary(uniqueKeysWithValues: samples(on: day).map { ($0.timestamp, $0) })
            for s in new { merged[s.timestamp] = s }
            let sorted = merged.values.sorted { $0.timestamp < $1.timestamp }
            cache[k] = sorted
            try? JSONEncoder().encode(sorted).write(to: dir.appendingPathComponent("\(k).json"), options: .atomic)
        }
        let newWorkouts = file.workouts.filter { !workouts.contains($0) }
        if !newWorkouts.isEmpty {
            workouts = (workouts + newWorkouts).sorted { $0.start > $1.start }
            try? JSONEncoder().encode(workouts).write(to: dir.appendingPathComponent("workouts.json"), options: .atomic)
        }
    }

    func summary(for day: Date) -> DaySummary {
        let s = samples(on: day)
        let hrs = s.filter(\.hasHeartRate).map(\.heartRate)
        return DaySummary(day: calendar.startOfDay(for: day),
                          steps: s.reduce(0) { $0 + $1.stepCount },
                          calories: s.reduce(0) { $0 + $1.calories },
                          activeMinutes: s.filter(\.isActive).count,
                          restingHR: hrs.sorted().prefix(max(1, hrs.count / 10)).last,
                          averageHR: hrs.isEmpty ? nil : hrs.reduce(0, +) / hrs.count)
    }

    func lastDays(_ n: Int) -> [DaySummary] {
        let today = calendar.startOfDay(for: Date())
        return (0..<n).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }.map(summary(for:))
    }

    func deleteAll() {
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        cache.removeAll(); workouts.removeAll()
    }
}
