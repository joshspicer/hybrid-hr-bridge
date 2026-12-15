import Foundation
import FossilKit

/// Alarm management. Every change — editor, Siri/Shortcuts, dev server — goes through
/// `settings.alarms`, whose `didSet` lands here: limits are enforced, one-shot alarms get their ring
/// date, and the list is pushed to the watch (debounced), or queued until the watch connects.
///
/// Protocol: AlarmsSetRequest (plain put of the whole list to 0x0A00, see FossilKit `WatchAlarm`).
/// The watch keeps no on/off state, so disabled alarms are simply left out of the list.
extension AppModel {
    enum AlarmSyncResult: Equatable {
        case synced
        case queued
        case failed(String)

        var sentence: String {
            switch self {
            case .synced: "Saved to your watch."
            case .queued: "Saved. It will be sent to your watch when it next connects."
            case .failed(let e): "Saved, but sending to the watch failed (\(e)). It will retry on the next connection."
            }
        }
    }

    /// The next alarm to ring, if any.
    var nextAlarm: (alarm: WatchAlarm, date: Date)? {
        let now = Date()
        return settings.alarms.compactMap { a in a.nextFire(after: now).map { (a, $0) } }.min { $0.1 < $1.1 }
    }

    var activeAlarmCount: Int { settings.alarms.filter(\.enabled).count }

    func alarmsDidChange(from previous: [WatchAlarm]) {
        let (alarms, trimmed) = Self.normalize(settings.alarms, previous: previous)
        if trimmed {
            show("Your watch holds \(WatchAlarm.maxActive) alarms. Turn one off first.", error: true)
            log.warning("Alarms", "more than \(WatchAlarm.maxActive) alarms enabled — extra ones turned off")
        }
        if alarms != settings.alarms {
            settings.alarms = alarms // re-enters once with the normalized list
            return
        }
        log.info("Alarms", "alarm list changed: \(describe(alarms))")
        if !settings.alarmsPendingSync { settings.alarmsPendingSync = true }
        alarmSyncTask?.cancel()
        alarmSyncTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000) // coalesce rapid edits (toggles, steppers)
            guard !Task.isCancelled, let self else { return }
            _ = await self.syncAlarms(quiet: true)
        }
    }

    /// Enforces the watch's rules on an edited list:
    /// * at most `WatchAlarm.maxActive` enabled (Gadgetbridge: 5 slots). Newly enabled alarms are
    ///   turned off first, so an edit can't knock out an alarm that was already on;
    /// * enabled one-shot alarms get `oneShotDate` (when they'll ring), re-stamped when edited,
    ///   so the app can turn them off afterwards; repeating or disabled alarms have none.
    nonisolated static func normalize(_ list: [WatchAlarm], previous: [WatchAlarm], now: Date = Date(),
                                      calendar: Calendar = .current) -> (alarms: [WatchAlarm], trimmed: Bool) {
        var alarms = list
        let wasEnabled = Set(previous.filter(\.enabled).map(\.id))
        var enabled = alarms.filter(\.enabled).count
        let trimmed = enabled > WatchAlarm.maxActive
        for i in alarms.indices.reversed() where enabled > WatchAlarm.maxActive && alarms[i].enabled && !wasEnabled.contains(alarms[i].id) {
            alarms[i].enabled = false
            enabled -= 1
        }
        for i in alarms.indices.reversed() where enabled > WatchAlarm.maxActive && alarms[i].enabled {
            alarms[i].enabled = false
            enabled -= 1
        }
        for i in alarms.indices {
            let a = alarms[i]
            guard a.enabled, a.repeatWeekdays.isEmpty else {
                if a.oneShotDate != nil { alarms[i].oneShotDate = nil }
                continue
            }
            let old = previous.first { $0.id == a.id }
            let edited = old.map { !$0.enabled || $0.hour != a.hour || $0.minute != a.minute || !$0.repeatWeekdays.isEmpty } ?? true
            if a.oneShotDate == nil || edited {
                alarms[i].oneShotDate = calendar.nextDate(after: now, matching: DateComponents(hour: a.hour, minute: a.minute),
                                                          matchingPolicy: .nextTime)
            }
        }
        return (alarms, trimmed)
    }

    /// Pushes the alarm list now if the watch is connected; otherwise leaves it queued.
    @discardableResult
    func syncAlarms(quiet: Bool = false) async -> AlarmSyncResult {
        guard let w = watch, isConnected else {
            log.info("Alarms", "watch not connected — alarm list queued for the next connection")
            return .queued
        }
        let alarms = settings.alarms
        do {
            try await w.setAlarms(alarms)
            // Only clear the flag if nothing changed while we were sending.
            if settings.alarms == alarms { settings.alarmsPendingSync = false }
            log.info("Alarms", "watch has \(alarms.filter(\.enabled).count) alarm(s)")
            await updateWatchFace() // alarm icon, now that the watch confirmed the list
            if !quiet { show("Alarms saved to watch") }
            return .synced
        } catch {
            log.error("Alarms", "sending alarms failed: \(error.localizedDescription)")
            if !quiet { show("Couldn't send alarms: \(error.localizedDescription)", error: true) }
            return .failed(error.localizedDescription)
        }
    }

    /// Compares the watch's alarm file with this phone's list. The phone is the source of truth (the
    /// watch can't edit alarms), so a watch that was reset or changed by another app gets ours again.
    func checkWatchAlarms() async {
        guard let watch, authenticated else { return }
        do {
            if try await watch.watchHasAlarms(settings.alarms) { return }
            log.warning("Alarms", "the watch's alarms didn't match this phone's list; sending them again")
            settings.alarmsPendingSync = true
            await syncAlarms(quiet: true)
        } catch {
            log.warning("Alarms", "couldn't read the watch's alarms: \(error.localizedDescription)")
        }
    }

    /// Turns off one-shot alarms whose time has passed (the change re-syncs the list).
    func expireOneShotAlarms() {
        let now = Date()
        var alarms = settings.alarms
        var expired: [String] = []
        for i in alarms.indices where alarms[i].enabled && alarms[i].repeatWeekdays.isEmpty {
            if let d = alarms[i].oneShotDate, d < now {
                alarms[i].enabled = false
                expired.append(alarms[i].timeText)
            }
        }
        guard !expired.isEmpty else { return }
        log.info("Alarms", "one-shot alarm(s) at \(expired.joined(separator: ", ")) rang — turning off")
        settings.alarms = alarms
    }

    /// Waits for alarms already queued to be sent (used by Siri / Shortcuts to report the outcome).
    func settleAlarms() async -> AlarmSyncResult {
        alarmSyncTask?.cancel()
        guard await ensureConnected(timeout: 12) else { return .queued }
        return settings.alarmsPendingSync ? await syncAlarms(quiet: true) : .synced
    }

    private func describe(_ alarms: [WatchAlarm]) -> String {
        alarms.isEmpty ? "none" : alarms.map { a in
            let days = a.repeatWeekdays.isEmpty ? "once" : a.repeatWeekdays.sorted().map { Calendar.current.veryShortWeekdaySymbols[$0 - 1] }.joined()
            return "\(a.timeText) \(days)\(a.enabled ? "" : " (off)")"
        }.joined(separator: ", ")
    }
}

extension AppModel {
    /// Connects if needed (for Siri / Shortcuts runs) and waits up to `timeout` seconds.
    func ensureConnected(timeout: TimeInterval = 15) async -> Bool {
        if isConnected { return true }
        guard let known = settings.knownWatch else { return false }
        switch link {
        case .idle, .failed: Task { await connect(known) }
        default: break // already connecting / waiting for the watch
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !isConnected {
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return isConnected
    }
}
