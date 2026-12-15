import AppIntents
import FossilKit

/// An app or watchface installed on the watch (as of the last connection).
struct WatchAppEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Watch App"
    static let defaultQuery = WatchAppQuery()

    let id: String
    var isWatchface: Bool { !id.hasSuffix("App") } // Gadgetbridge's heuristic, as InstalledApp

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(id)", subtitle: isWatchface ? "Watchface" : "App")
    }
}

struct WatchAppQuery: EntityQuery {
    @MainActor func entities(for identifiers: [String]) async throws -> [WatchAppEntity] { identifiers.map(WatchAppEntity.init) }
    @MainActor func suggestedEntities() async throws -> [WatchAppEntity] { AppModel.shared.settings.knownApps.map(WatchAppEntity.init) }
}

struct SendWatchNotificationIntent: AppIntent {
    static let title: LocalizedStringResource = "Send Notification to Watch"
    static let description = IntentDescription("Shows a notification on your watch. Combine with Shortcuts automations to forward anything iOS doesn't share with the watch.")

    @Parameter(title: "Title", default: "Shortcuts") var title: String
    @Parameter(title: "Message") var message: String

    static var parameterSummary: some ParameterSummary { Summary("Send \(\.$message) to watch") { \.$title } }

    @MainActor func perform() async throws -> some IntentResult {
        try await IntentSupport.run("Send notification") { w in
            try await w.showNotification(appIdentifier: "generic", sender: title, message: message, id: UInt32.random(in: 1...UInt32.max))
        }
        return .result()
    }
}

struct FindWatchIntent: AppIntent {
    static let title: LocalizedStringResource = "Find My Watch"
    static let description = IntentDescription("Vibrates your watch until you press a button on it.")

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let pressed = try await IntentSupport.run("Find watch") { try await $0.findWatch() }
        return .result(dialog: pressed ? "Found it!" : "Your watch vibrated, but no button was pressed.")
    }
}

struct SyncWatchIntent: AppIntent {
    static let title: LocalizedStringResource = "Sync Watch"
    static let description = IntentDescription("Sets the time, fetches activity, and sends weather and calendar.")

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = AppModel.shared
        _ = try await IntentSupport.watch("Sync watch")
        await model.syncTime()
        await model.fetchActivity(quiet: true)
        if model.settings.weatherEnabled { await model.sendWeather(quiet: true) }
        if model.settings.calendarEnabled { await model.services.calendar.push(quiet: true) }
        if model.settings.alarmsPendingSync { await model.syncAlarms(quiet: true) }
        let steps = model.config?.stepCount.map { " \($0) steps today." } ?? ""
        return .result(dialog: "Watch synced.\(steps)")
    }
}

struct GetWatchBatteryIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Watch Battery Level"

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<Int> {
        let level = try await IntentSupport.run("Battery level") { try await $0.readBattery() }
        guard let level else { throw IntentError.failed("the watch didn't report its battery") }
        AppModel.shared.battery = level
        return .result(value: level, dialog: "Your watch battery is at \(level)%.")
    }
}

struct OpenWatchAppIntent: AppIntent {
    static let title: LocalizedStringResource = "Open App on Watch"

    @Parameter(title: "App") var app: WatchAppEntity

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$app) on watch") }

    @MainActor func perform() async throws -> some IntentResult {
        try await IntentSupport.run("Open \(app.id)") { try await $0.startApp(app.id) }
        return .result()
    }
}

struct SetWatchfaceIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Watchface"

    @Parameter(title: "Watchface") var face: WatchAppEntity

    static var parameterSummary: some ParameterSummary { Summary("Set watchface to \(\.$face)") }

    @MainActor func perform() async throws -> some IntentResult {
        try await IntentSupport.run("Watchface \(face.id)") { try await $0.activateWatchface(face.id) }
        return .result()
    }
}

/// Siri phrases and Spotlight / Shortcuts / Action button entries. Every phrase must name the app.
struct HybridHRShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SetWatchAlarmIntent(), phrases: [
            "Set an alarm on my watch with \(.applicationName)",
            "Add a \(.applicationName) alarm",
        ], shortTitle: "Set Watch Alarm", systemImageName: "alarm")
        AppShortcut(intent: NextWatchAlarmIntent(), phrases: [
            "When is my next \(.applicationName) alarm",
            "Next watch alarm in \(.applicationName)",
        ], shortTitle: "Next Alarm", systemImageName: "alarm.waves.left.and.right")
        AppShortcut(intent: SetAllWatchAlarmsIntent(), phrases: [
            "Turn \(\.$state) my \(.applicationName) alarms",
            "Turn \(\.$state) all watch alarms in \(.applicationName)",
        ], shortTitle: "All Alarms On/Off", systemImageName: "alarm.fill")
        AppShortcut(intent: FindWatchIntent(), phrases: [
            "Find my watch with \(.applicationName)",
            "Where's my watch in \(.applicationName)",
        ], shortTitle: "Find Watch", systemImageName: "dot.radiowaves.left.and.right")
        AppShortcut(intent: SyncWatchIntent(), phrases: [
            "Sync my watch with \(.applicationName)",
        ], shortTitle: "Sync Watch", systemImageName: "arrow.triangle.2.circlepath")
        AppShortcut(intent: GetWatchBatteryIntent(), phrases: [
            "What's my \(.applicationName) battery",
            "Watch battery in \(.applicationName)",
        ], shortTitle: "Watch Battery", systemImageName: "battery.75percent")
        AppShortcut(intent: SendWatchNotificationIntent(), phrases: [
            "Send a notification to my watch with \(.applicationName)",
        ], shortTitle: "Notify Watch", systemImageName: "bell.badge")
        AppShortcut(intent: OpenWatchAppIntent(), phrases: [
            "Open \(\.$app) on my watch with \(.applicationName)",
        ], shortTitle: "Open Watch App", systemImageName: "square.grid.2x2")
        AppShortcut(intent: SetWatchfaceIntent(), phrases: [
            "Set my watchface to \(\.$face) with \(.applicationName)",
        ], shortTitle: "Set Watchface", systemImageName: "applewatch")
    }
}
