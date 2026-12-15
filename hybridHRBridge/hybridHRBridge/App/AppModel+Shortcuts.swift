import UIKit
import CryptoKit
import UserNotifications
import FossilKit

/// Watch buttons that run iPhone Shortcuts.
///
/// The watch can only bind a button to an *app*, so the bundled shortcutApp (apps/shortcut) is installed
/// once per button under its own name, shortcut1App … shortcut6App. A press opens that copy, which sends
/// `{"type":"shortcut_run","app":"shortcut3App"}`; this file runs the shortcut and answers with a status
/// line for the watch screen.
///
/// iOS only lets an app start a shortcut while it's in front (it opens the Shortcuts URL scheme:
/// https://support.apple.com/guide/shortcuts/run-a-shortcut-from-a-url-apd624386f42/ios). In the
/// background the phone shows a notification instead; tapping it runs the shortcut.
enum ShortcutButtons {
    /// Slot numbers are fixed per button position so a copy's name never changes meaning.
    static let positions: [(slot: Int, title: String, keyPath: WritableKeyPath<ButtonLayout, String>)] = [
        (1, "Top press", \.topShort), (2, "Top hold", \.topLong),
        (3, "Middle press", \.middleShort), (4, "Middle hold", \.middleLong),
        (5, "Bottom press", \.bottomShort), (6, "Bottom hold", \.bottomLong),
    ]
    static func appName(_ slot: Int) -> String { "shortcut\(slot)App" }
    static func slot(of app: String) -> Int? {
        guard app.hasPrefix("shortcut"), app.hasSuffix("App") else { return nil }
        return Int(app.dropFirst("shortcut".count).dropLast("App".count))
    }
    static func title(_ slot: Int) -> String { positions.first { $0.slot == slot }?.title ?? "Button" }

    nonisolated static let bundled: Data? = Bundle.main.url(forResource: "shortcutApp", withExtension: "wapp").flatMap { try? Data(contentsOf: $0) }
    nonisolated static let bundledBuild: String? = bundled.map { SHA256.hash(data: $0).prefix(8).map { String(format: "%02x", $0) }.joined() }

    /// The URL that runs `name`, and comes back to this app with the result.
    static func runURL(_ name: String, slot: Int) -> URL? {
        var c = URLComponents(string: "shortcuts://x-callback-url/run-shortcut")!
        let back = "hybridhrbridge://shortcut-result?slot=\(slot)&result="
        c.queryItems = [URLQueryItem(name: "name", value: name),
                        URLQueryItem(name: "x-success", value: back + "done"),
                        URLQueryItem(name: "x-error", value: back + "error"),
                        URLQueryItem(name: "x-cancel", value: back + "cancel")]
        return c.url
    }

    /// What the watch should have: one copy per button set to a shortcut, labelled with its name.
    struct Plan: Sendable {
        var copies: [(name: String, title: String, label: String)] = []
        /// Install every copy even if the watch has one (the bundled app changed since last time).
        var reinstall = false
        var build: String?
    }
}

extension AppModel {
    func shortcutName(slot: Int) -> String? {
        let name = settings.buttonShortcuts["\(slot)"]?.trimmingCharacters(in: .whitespaces) ?? ""
        return name.isEmpty ? nil : name
    }

    func shortcutAppPlan(_ s: AppSettings) -> ShortcutButtons.Plan {
        var plan = ShortcutButtons.Plan(build: ShortcutButtons.bundledBuild)
        plan.reinstall = s.shortcutAppBuild != (ShortcutButtons.bundledBuild ?? "")
        for p in ShortcutButtons.positions where s.watch.buttons[keyPath: p.keyPath] == ShortcutButtons.appName(p.slot) {
            let label = s.buttonShortcuts["\(p.slot)"]?.trimmingCharacters(in: .whitespaces) ?? ""
            plan.copies.append((ShortcutButtons.appName(p.slot), label.isEmpty ? "Shortcut" : label, label))
        }
        return plan
    }

    /// Installs missing (or outdated) copies, then sends each its label. Runs inside `perform`.
    nonisolated static func prepareShortcutApps(_ plan: ShortcutButtons.Plan, on w: HybridHRWatch) async throws {
        guard !plan.copies.isEmpty else { return }
        guard let data = ShortcutButtons.bundled else { throw FossilError.unexpectedResponse("shortcutApp.wapp is missing from the app") }
        let wapp = try WappFile(data: data)
        let installed = Set(await w.installedApps.map(\.name))
        for copy in plan.copies where plan.reinstall || !installed.contains(copy.name) {
            FossilLog.info("Shortcuts", "installing \(copy.name) for “\(copy.title)”")
            try await w.install(wapp.renamed(to: copy.name, title: copy.title).encoded())
        }
        var labels: [String: Any] = [:]
        for copy in plan.copies { labels["\(copy.name)._.config.label"] = copy.label }
        try await w.sendJSON(WatchJSON.push(labels))
    }

    /// After an app update, reinstalls the shortcut button copies from the bundled build (on connect).
    func updateShortcutAppsIfOutdated() async {
        let plan = shortcutAppPlan(settings)
        guard plan.reinstall, !plan.copies.isEmpty, let build = plan.build else { return }
        if await perform("Update shortcut buttons", quiet: true, banner: false, { try await Self.prepareShortcutApps(plan, on: $0) }) != nil {
            settings.shortcutAppBuild = build
        }
    }

    /// A shortcut button was pressed on the watch.
    func runButtonShortcut(app: String, request: WatchRequest) async {
        let status = await runShortcut(slot: ShortcutButtons.slot(of: app))
        await reply(request, ["\(app)._.config.status": status])
    }

    /// Runs the slot's shortcut now if this app is in front, otherwise asks via a notification.
    /// Returns the line to show on the watch (kept short: three lines fit).
    func runShortcut(slot: Int?) async -> String {
        guard let slot, let name = shortcutName(slot: slot), let url = ShortcutButtons.runURL(name, slot: slot) else {
            log.warning("Shortcuts", "button pressed but no shortcut is set for slot \(slot.map(String.init) ?? "?")")
            return "No shortcut set. Pick one in the iPhone app: Buttons."
        }
        if UIApplication.shared.applicationState == .active, await UIApplication.shared.open(url) {
            log.info("Shortcuts", "running “\(name)” (\(ShortcutButtons.title(slot)))")
            return "Running on iPhone"
        }
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .authorized else {
            log.warning("Shortcuts", "can't ask to run “\(name)”: notifications are off for this app")
            return "Allow notifications for this app on your iPhone"
        }
        let content = UNMutableNotificationContent()
        content.title = "Run “\(name)”"
        content.body = "Your watch's \(ShortcutButtons.title(slot).lowercased()) button. Tap to run it."
        content.sound = .default
        content.interruptionLevel = .active
        content.userInfo = [Self.shortcutSlotKey: slot]
        try? await center.add(UNNotificationRequest(identifier: "shortcut-\(slot)", content: content, trigger: nil))
        log.info("Shortcuts", "asked to run “\(name)” with a notification (app not in front)")
        return "Unlock your iPhone and tap the notification"
    }

    static let shortcutSlotKey = "shortcutSlot"

    /// `hybridhrbridge://shortcut-result?slot=N&result=done|error|cancel` from Shortcuts' x-callback.
    func handleShortcutResult(_ url: URL) async {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let slot = items.first(where: { $0.name == "slot" })?.value.flatMap(Int.init) else { return }
        let result = items.first { $0.name == "result" }?.value ?? "done"
        let status = ["done": "Done", "cancel": "Cancelled"][result] ?? "The shortcut failed"
        log.info("Shortcuts", "\(ShortcutButtons.title(slot)) shortcut: \(result)")
        await perform("Shortcut result", quiet: true, banner: false) { w in
            try await w.sendJSON(WatchJSON.push(["\(ShortcutButtons.appName(slot))._.config.status": status]))
        }
    }

    /// Asked when the user first picks a shortcut for a button, so background presses can notify.
    func requestNotificationPermission() async {
        let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
        log.info("Shortcuts", "notification permission \(granted ? "granted" : "not granted")")
    }
}

/// Routes notification taps (run the shortcut) and shows our notifications while the app is open.
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationRouter()

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let slot = response.notification.request.content.userInfo[AppModel.shortcutSlotKey] as? Int else { return }
        await MainActor.run {
            guard let name = AppModel.shared.shortcutName(slot: slot), let url = ShortcutButtons.runURL(name, slot: slot) else { return }
            log.info("Shortcuts", "running “\(name)” from the notification")
            UIApplication.shared.open(url)
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
