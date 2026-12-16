import UIKit
import CryptoKit
import EventKit
import FossilKit

/// The bundled "At a Glance" watchfaces (apps/ataglance). The face keeps time and moves to the next event
/// on its own; this file sends what only the phone knows, under `customWatchFace._.config.*` (the
/// namespace Gadgetbridge's face uses, which the calendar sync and button setup also target): icons,
/// utc_offset (minutes), hour24, wx (AppModel+Aviation) and tz2 (SecondZone). The full key list is at the top of app.js.
/// To add an icon: draw it into the face (icon_images in app.js), then add a rule to `faceIcons()`.
nonisolated enum WatchFace { // constant data and bundle lookups, used from nonisolated default arguments
    /// The designs, each its own watch app built from the same app.js (apps/ataglance, `make bundle`), so
    /// a face only carries its own layouts. All read the same `customWatchFace._.config.*` keys, which the
    /// watch hands to whichever face is showing, so switching designs needs nothing resent.
    static let designs: [(name: String, title: String, summary: String)] = [
        ("ataGlance", "At a Glance", "Date, UTC hour, airport weather, rain and temperature, next event."),
    ]
    /// Designs this app no longer ships; `updateFaceIfOutdated` takes them off the watch.
    static let retired = ["ataGlanceSplit"]
    static let name = designs[0].name
    static func isOurs(_ app: String) -> Bool { designs.contains { $0.name == app } }
    static func bundled(_ name: String) -> Data? {
        Bundle.main.url(forResource: name, withExtension: "wapp").flatMap { try? Data(contentsOf: $0) }
    }
    /// Identifies a bundled build, so a face installed from an older app version gets updated.
    static func build(of name: String) -> String? {
        bundled(name).map { SHA256.hash(data: $0).prefix(8).map { String(format: "%02x", $0) }.joined() }
    }

    /// The status icons the face can show, with the rule for each (for the settings screen).
    static let iconRules: [(name: String, title: String, symbol: String)] = [
        ("alarm", "An alarm is set on the watch", "alarm"),
        ("focus", "A Focus is on (set up in Settings ▸ Focus)", "moon.fill"),
        ("phone_low", "iPhone battery is below 20%", "iphone.gen3"),
        ("watch_low", "Watch battery is below 20%", "applewatch"),
        ("no_phone", "The watch can't reach this app (shown by the watch itself)", "iphone.slash"),
    ]
}

extension AppModel {
    /// Any At a Glance design is on the watch, so it needs the phone's data.
    var faceInstalled: Bool { apps.contains { WatchFace.isOurs($0.name) } }

    /// Which status icons apply right now. Alarms count only once the watch confirmed them.
    func faceIcons() -> [String] {
        var icons: [String] = []
        if settings.alarms.contains(where: \.enabled), !settings.alarmsPendingSync { icons.append("alarm") }
        if settings.focusActive { icons.append("focus") }
        let device = UIDevice.current
        if device.isBatteryMonitoringEnabled, device.batteryLevel >= 0, device.batteryLevel < 0.2, device.batteryState == .unplugged {
            icons.append("phone_low")
        }
        if let watch = battery, watch < 20 { icons.append("watch_low") } // read on connect and when the watch reports it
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
            "customWatchFace._.config.wx": aviationWatchStatus(),
            "customWatchFace._.config.local": localWeatherStatus(),
            "customWatchFace._.config.tz2": SecondZone.status(settings.secondZone, custom: settings.secondZoneLabel),
        ]
        // Sorted JSON, so nested dictionaries compare the same every time.
        let key = (try? JSONSerialization.data(withJSONObject: status, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? ""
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

    /// After an app update, replaces each installed design with its bundled build (on connect). The face's
    /// settings live on the phone and are sent again right after, so nothing is lost.
    func updateFaceIfOutdated() async {
        // A retired design (At a Glance Split, 2026-12) comes off the watch, which has little room for apps
        // (docs/IPHONE_INTEGRATION.md). Nothing is lost: a face's settings live in this app.
        for app in apps.filter({ WatchFace.retired.contains($0.name) }) {
            if settings.selectedWatchface == app.name { await useAtAGlanceFace() }
            log.info("Face", "removing \(app.name): this app no longer includes it")
            await uninstall(app)
        }
        for app in apps where WatchFace.isOurs(app.name) && settings.faceBuilds[app.name] != WatchFace.build(of: app.name) {
            log.info("Face", "updating \(app.name)")
            do {
                try await installFace(app.name)
                // On hardware the watch kept drawing the old build after it was replaced while on screen;
                // selecting it again loads the new one.
                if settings.selectedWatchface == app.name {
                    _ = await perform("Reload watchface", quiet: true, banner: false) { try await $0.activateWatchface(app.name) }
                }
            } catch {
                log.warning("Face", "couldn't update \(app.name): \(error.localizedDescription)")
            }
        }
    }

    /// Installs a bundled design (if it isn't the current build) and makes it the watchface; `activate`
    /// sends it its data.
    func useAtAGlanceFace(_ name: String = WatchFace.name) async {
        do {
            if !apps.contains(where: { $0.name == name }) || settings.faceBuilds[name] != WatchFace.build(of: name) {
                try await installFace(name)
            }
            if let app = apps.first(where: { $0.name == name }) { await activate(app) }
        } catch {
            show("Couldn't install the watchface: \(error.localizedDescription)", error: true)
        }
    }

    private func installFace(_ name: String) async throws {
        guard let data = WatchFace.bundled(name) else { throw FossilError.unexpectedResponse("\(name).wapp is missing from the app") }
        try await install(data)
        settings.faceBuilds[name] = WatchFace.build(of: name)
        lastFaceStatus = "" // a reinstalled face starts from its defaults
    }

    /// The face's `local` value (apps/ataglance/app.js): the temperature and sky, and the rain and snow
    /// spells (WeatherService.rainWindows) in unix seconds, so the face counts down by itself. `until`: the
    /// face hides both pills then, if no newer report came (the phone was away). It's two to four hours
    /// after the fetch, in 2-hour steps, so it changes, and the face is sent anything, at most every two
    /// hours when nothing else did. Empty with weather off or nothing fetched yet.
    func localWeatherStatus() -> [String: Any] {
        let weather = services.weather
        guard settings.weatherEnabled, let report = weather.lastReport, let at = weather.lastFetched else { return [:] }
        let step = 7200
        var out: [String: Any] = ["temp": "\(report.temperature)°", "sky": weather.lastSky,
                                  "until": Int(at.timeIntervalSince1970) / step * step + 2 * step]
        if let rain = weather.lastRain {
            out["rain"] = rain.map { w -> [String: Any] in
                ["start": Int(w.start.timeIntervalSince1970), "end": w.end.map { Int($0.timeIntervalSince1970) } ?? 0, "snow": w.snow]
            }
        }
        return out
    }

    /// Sends the faces everything fresh: a new airport report (if one could be out), the calendar and the
    /// status. Pull to refresh, selecting a face and a wrist flick on the face all come here.
    func refreshFaceData(reason: String) async {
        guard faceInstalled, isConnected else { return }
        log.info("Face", "refreshing face data (\(reason))")
        FocusStatus.refresh(self)
        if settings.aviation.enabled { await refreshAviationWeather(force: aviationFetchWorthwhile) }
        if settings.calendarEnabled { await services.calendar.push(quiet: true) }
        await updateWatchFace(force: true)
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
