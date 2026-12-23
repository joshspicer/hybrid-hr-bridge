import Foundation
import EventKit
import FossilKit

/// Answers requests from custom watch apps (`req_data` on the watch → `{"req":{"id":N, …}}` here).
///
/// Reply format follows Gadgetbridge's commuteApp handling: `{"res":{"id":N,"set":{"<app>._.config.<key>": …}}}`,
/// which the app receives as config. Add a case here to give your own app phone data.
extension AppModel {
    func answerAppRequest(_ req: WatchRequest) async {
        guard case .other = req.kind,
              let json = try? JSONSerialization.jsonObject(with: Data(req.rawJSON.utf8)) as? [String: Any],
              let type = json["type"] as? String else { return }
        switch type {
        case "glance_refresh":
            let lines = glanceLines()
            log.info("AppRequest", "glanceApp asked for data → \(lines.count) line(s)")
            await reply(req, ["glanceApp._.config.lines": lines])
        case "face_refresh":
            // A wrist flick on At a Glance. The reply closes the watch's request; the data follows as pushes.
            await reply(req, [:])
            await refreshFaceData(reason: "wrist flick")
        case "wx_refresh":
            // At a Glance asks every Update Every minutes and, once its report is out of date, every few
            // minutes until a new one comes: the watch waking the app is how this polls in the background.
            // The face gets only what changed (updateWatchFace dedupes), so an ask with nothing new is silent.
            await reply(req, [:])
            if settings.aviation.enabled { await refreshAviationWeather(force: aviationFetchWorthwhile) }
            // Local weather rides along (cached for 30 minutes), for the face's rain and temperature pills.
            if settings.weatherEnabled, faceInstalled {
                _ = await services.weather.currentReport()
                await updateWatchFace()
            }
        case "shortcut_run":
            await runButtonShortcut(app: json["app"] as? String ?? "", request: req)
        case "log":
            break // already in the log via remember(); apps use this for debugging
        default:
            log.debug("AppRequest", "no handler for request type “\(type)”")
        }
    }

    /// Short lines for glanceApp (≈ 30 characters fit on the round screen).
    func glanceLines(now: Date = Date()) -> [String] {
        var lines: [String] = []
        if let event = nextCalendarEvent(after: now) {
            let day = Calendar.current.isDateInToday(event.startDate) ? "" : event.startDate.formatted(.dateTime.weekday(.abbreviated)) + " "
            lines.append("\(day)\(event.startDate.formatted(date: .omitted, time: .shortened)) \(event.title ?? "Event")".prefixed(34))
        }
        if let next = nextAlarm {
            lines.append("Alarm \(next.alarm.timeText) \(next.alarm.title == "Alarm" ? "" : next.alarm.title)".trimmingCharacters(in: .whitespaces).prefixed(34))
        }
        if let steps = config?.stepCount {
            let goal = config?.stepGoal ?? settings.stepGoal
            lines.append("\(steps.formatted()) of \(goal.formatted()) steps")
        }
        if let battery { lines.append("Watch battery \(battery)%") }
        // iOS formats "9:30 AM" and "3,690" with narrow/no-break spaces in many locales; send plain ones.
        return lines.isEmpty ? ["Nothing to show"] : lines.map { $0.replacingOccurrences(of: "[\\u00A0\\u2009\\u202F]", with: " ", options: .regularExpression) }
    }

    /// Only reads the calendar when access was already granted (never prompts from a watch request).
    private func nextCalendarEvent(after now: Date) -> EKEvent? {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return nil }
        let store = EKEventStore()
        let predicate = store.predicateForEvents(withStart: now, end: now.addingTimeInterval(24 * 3600), calendars: nil)
        return store.events(matching: predicate).filter { !$0.isAllDay && $0.startDate >= now }.min { $0.startDate < $1.startDate }
    }

    func reply(_ req: WatchRequest, _ set: [String: Any]) async {
        await perform("Answer watch app", quiet: true, banner: false) { w in
            try await w.sendJSON(WatchJSON.response(id: req.id, set))
        }
    }
}

private extension String {
    func prefixed(_ n: Int) -> String { count > n ? String(prefix(n - 3)) + "..." : self } // ASCII: watch fonts
}
