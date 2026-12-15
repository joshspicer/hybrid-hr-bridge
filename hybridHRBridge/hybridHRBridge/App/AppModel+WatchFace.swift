import UIKit
import EventKit
import FossilKit

/// The bundled "At a Glance" watchface (apps/ataglance): date, UTC hour, next calendar event and a row
/// of status icons. The face keeps time and rolls over to the next event on its own; this file sends
/// what only the phone knows, under `customWatchFace._.config.*` (the namespace Gadgetbridge's face uses,
/// which the calendar sync already targets):
///   icons ["alarm", "focus", "rain", "phone_low"], utc_offset (minutes), hour24.
/// The watch adds "no_phone" itself. To add an icon: draw it into the face (icons + icon_images in
/// app.js), then add a rule to `faceIcons()`. Older faces skip names they don't know.
enum WatchFace {
    static let name = "ataGlance"
    static let bundled: Data? = Bundle.main.url(forResource: name, withExtension: "wapp").flatMap { try? Data(contentsOf: $0) }

    /// The status icons the face can show, with the rule for each (for the settings screen).
    static let iconRules: [(name: String, title: String, symbol: String)] = [
        ("alarm", "An alarm is set on the watch", "alarm"),
        ("focus", "A Focus is on (set up in Settings ▸ Focus)", "moon.fill"),
        ("rain", "Rain is likely today (50% or more)", "umbrella.fill"),
        ("phone_low", "iPhone battery is below 20%", "iphone.gen3"),
        ("no_phone", "The watch can't reach this app (shown by the watch itself)", "iphone.slash"),
    ]
}

extension AppModel {
    var faceInstalled: Bool { apps.contains { $0.name == WatchFace.name } }

    /// Which status icons apply right now. Alarms count only once the watch confirmed them.
    func faceIcons() -> [String] {
        var icons: [String] = []
        if settings.alarms.contains(where: \.enabled), !settings.alarmsPendingSync { icons.append("alarm") }
        if settings.focusActive { icons.append("focus") }
        if let report = services.weather.lastReport, settings.weatherEnabled, report.rainChance >= 50 { icons.append("rain") }
        let device = UIDevice.current
        if device.isBatteryMonitoringEnabled, device.batteryLevel >= 0, device.batteryLevel < 0.2, device.batteryState == .unplugged {
            icons.append("phone_low")
        }
        return icons
    }

    /// Sends the face its status if it changed since the last send (or `force`, e.g. after connecting:
    /// the watch may have restarted). Cheap to call often; only differences reach the watch.
    func updateWatchFace(force: Bool = false) async {
        guard faceInstalled, authenticated, isConnected else { return }
        let status: [String: Any] = [
            "customWatchFace._.config.icons": faceIcons(),
            "customWatchFace._.config.utc_offset": TimeZone.current.secondsFromGMT() / 60,
            "customWatchFace._.config.hour24": !(DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "").contains("a"),
        ]
        let key = String(describing: status.sorted { $0.key < $1.key })
        guard force || key != lastFaceStatus else { return }
        // Claimed before sending: connecting and coming to the foreground both ask at launch, and the
        // second call must see the first one's send in flight (seen as a double send on hardware).
        lastFaceStatus = key
        if await perform("Update watchface", quiet: true, banner: false, { try await $0.sendJSON(WatchJSON.push(status)) }) == nil {
            if lastFaceStatus == key { lastFaceStatus = "" } // failed: let the next call retry
        } else {
            log.info("Face", "status sent: icons \(faceIcons()), UTC\(TimeZone.current.secondsFromGMT() / 60 >= 0 ? "+" : "")\(TimeZone.current.secondsFromGMT() / 60) min")
        }
    }

    /// Installs the bundled face (if needed) and makes it the watchface.
    func useAtAGlanceFace() async {
        guard let data = WatchFace.bundled else { return show("The watchface is missing from this build", error: true) }
        do {
            if !faceInstalled { try await install(data) }
            if let app = apps.first(where: { $0.name == WatchFace.name }) { await activate(app) }
            if settings.calendarEnabled { await services.calendar.push(quiet: true) }
            await updateWatchFace(force: true)
        } catch {
            show("Couldn't install the watchface: \(error.localizedDescription)", error: true)
        }
    }

    /// Change sources that aren't already hooked elsewhere: phone battery and calendar edits.
    func observeFaceSources() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        let center = NotificationCenter.default
        for name in [UIDevice.batteryLevelDidChangeNotification, UIDevice.batteryStateDidChangeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in await AppModel.shared.updateWatchFace() }
            }
        }
        // Calendar edits: resend the event list (debounced: EventKit posts several at once).
        center.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) { _ in
            Task { @MainActor in AppModel.shared.calendarChanged() }
        }
    }

    func calendarChanged() {
        guard settings.calendarEnabled else { return }
        calendarPushTask?.cancel()
        calendarPushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self else { return }
            log.info("Face", "calendar changed — sending upcoming events")
            await self.services.calendar.push(quiet: true)
        }
    }
}
