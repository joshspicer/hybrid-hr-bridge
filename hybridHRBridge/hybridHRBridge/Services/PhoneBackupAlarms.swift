import Foundation
import AlarmKit
import SwiftUI
import AVFoundation
import UIKit
import FossilKit

/// Optional iPhone backup for watch alarms using AlarmKit (iOS 26+). By default it escalates: when the
/// watch alarm goes off the iPhone starts a countdown (a Live Activity with an I'm Up button,
/// BackupAlarmWidget), and rings with the system alarm UI when it ends, 5 minutes later. A delay of 0
/// rings both at once. The watch doesn't tell the phone when its alarm is dismissed (Gadgetbridge's
/// FossilHRWatchAdapter has no such event), so stopping the countdown is up to you.
///
/// AlarmKit with a schedule and a pre-alert countdown starts the countdown AT the scheduled time and
/// alerts when it ends (checked on the iOS 26.3 simulator: scheduled for t+90 s, preAlert 40 s →
/// countdown at t+90, alerting at t+130). So the alarm is scheduled at the watch alarm's own time.
///
/// Approach follows the open-source Pebble app (coredevices/mobileapp, AlarmKitBridge.swift): because the
/// system only presents alarms while the app is in the background, the app shows its own alert in front.
enum PhoneBackupAlarms {
    static var isSupported: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }

    /// Asks for permission (once). Returns whether backup alarms can be scheduled.
    static func requestAuthorization() async -> Bool {
        guard #available(iOS 26.0, *) else { return false }
        let state = (try? await AlarmManager.shared.requestAuthorization()) ?? AlarmManager.shared.authorizationState
        log.info("PhoneAlarm", "AlarmKit authorization: \(state)")
        return state == .authorized
    }

    static let defaultDelay = 5
    static let delayChoices = [0, 2, 5, 10, 15]

    static func delay(of alarm: WatchAlarm, in delays: [String: Int]) -> Int {
        max(0, delays[alarm.id.uuidString] ?? defaultDelay)
    }

    /// Makes the scheduled iPhone alarms match the enabled watch alarms that have a backup.
    static func reconcile(_ alarms: [WatchAlarm], backups: Set<UUID>, delays: [String: Int]) {
        guard #available(iOS 26.0, *) else { return }
        PhoneAlarmScheduler.shared.request(alarms.filter { $0.enabled && backups.contains($0.id) }
            .map { .init(alarm: $0, delay: delay(of: $0, in: delays)) })
    }

    /// "7:05": when the iPhone rings, in the phone's 12/24-hour style.
    static func ringTime(_ alarm: WatchAlarm, delay: Int) -> String {
        let minutes = (alarm.hour * 60 + alarm.minute + delay) % 1440
        var c = DateComponents(); c.hour = minutes / 60; c.minute = minutes % 60
        let date = Calendar.current.date(from: c) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }

    static func start() {
        guard #available(iOS 26.0, *) else { return }
        PhoneAlarmScheduler.shared.observe()
    }
}

@available(iOS 26.0, *)
@MainActor
final class PhoneAlarmScheduler {
    static let shared = PhoneAlarmScheduler()
    struct Backup: Equatable { var alarm: WatchAlarm; var delay: Int }
    private var observing = false
    private var player: AVAudioPlayer?
    /// Latest wanted list, applied one reconcile at a time (edits can arrive faster than AlarmKit calls finish,
    /// and interleaved cancel/schedule passes could otherwise schedule the same id twice).
    private var wanted: [Backup]?
    private var reconciling = false

    func request(_ alarms: [Backup]) {
        wanted = alarms
        guard !reconciling else { return }
        reconciling = true
        Task {
            while let next = wanted {
                wanted = nil
                await reconcile(next)
            }
            reconciling = false
        }
    }

    private func reconcile(_ wanted: [Backup]) async {
        let manager = AlarmManager.shared
        guard manager.authorizationState == .authorized else {
            if !wanted.isEmpty { log.warning("PhoneAlarm", "\(wanted.count) backup alarm(s) not scheduled: AlarmKit permission not granted") }
            return
        }
        let existing = (try? manager.alarms) ?? []
        // Leave a ringing or counting-down alarm alone; replace everything else (AlarmKit alarms are per-app).
        let busy = Set(existing.filter { $0.state == .alerting || $0.state == .countdown }.map(\.id))
        for a in existing where !busy.contains(a.id) { try? manager.cancel(id: a.id) }
        for b in wanted where !busy.contains(b.alarm.id) {
            do {
                try await schedule(b)
            } catch {
                log.error("PhoneAlarm", "couldn't schedule \(b.alarm.timeText): \(error.localizedDescription)")
            }
        }
        if !wanted.isEmpty || !existing.isEmpty {
            log.info("PhoneAlarm", "iPhone backup alarms: \(wanted.map { "\($0.alarm.timeText) +\($0.delay) min" }.joined(separator: ", ").ifEmpty("none"))")
        }
    }

    private func schedule(_ b: Backup) async throws {
        let w = b.alarm
        let time = Alarm.Schedule.Relative.Time(hour: w.hour, minute: w.minute)
        let weekdays: [Locale.Weekday] = [.sunday, .monday, .tuesday, .wednesday, .thursday, .friday, .saturday]
        let repeats: Alarm.Schedule.Relative.Recurrence = w.repeatWeekdays.isEmpty
            ? .never : .weekly(w.repeatWeekdays.sorted().map { weekdays[$0 - 1] })
        let title = w.title.isEmpty ? "Alarm" : w.title
        let alert = AlarmPresentation.Alert(
            title: LocalizedStringResource(stringLiteral: title),
            stopButton: AlarmButton(text: "Stop", textColor: .white, systemImageName: "stop.fill"))
        let metadata = BackupAlarmMetadata(title: title, ringsAt: PhoneBackupAlarms.ringTime(w, delay: b.delay))
        // With a delay, the countdown runs from the watch alarm's time and the alert comes at its end.
        let countdown = b.delay > 0 ? AlarmPresentation.Countdown(title: LocalizedStringResource(stringLiteral: "\(title): iPhone rings at \(metadata.ringsAt)")) : nil
        let attributes = AlarmAttributes<BackupAlarmMetadata>(presentation: AlarmPresentation(alert: alert, countdown: countdown),
                                                              metadata: metadata, tintColor: .orange)
        let configuration = AlarmManager.AlarmConfiguration<BackupAlarmMetadata>(
            countdownDuration: b.delay > 0 ? .init(preAlert: TimeInterval(b.delay * 60), postAlert: nil) : nil,
            schedule: .relative(.init(time: time, repeats: repeats)), attributes: attributes)
        _ = try await AlarmManager.shared.schedule(id: w.id, configuration: configuration)
    }

    // MARK: Foreground presentation

    func observe() {
        guard !observing else { return }
        observing = true
        Task {
            for await alarms in AlarmManager.shared.alarmUpdates { update(Self.current(alarms)) }
        }
        // Opening the app mid-countdown: alarmUpdates may say nothing new, so look again.
        Task {
            for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification) {
                update(Self.current((try? AlarmManager.shared.alarms) ?? []))
            }
        }
    }

    private static func current(_ alarms: [Alarm]) -> Alarm? {
        alarms.first { $0.state == .alerting } ?? alarms.first { $0.state == .countdown }
    }

    /// Worked out from the saved alarm (alarm updates carry no attributes, and the app may have been
    /// relaunched since it scheduled them).
    private func model(_ alarm: Alarm) -> AppModel.RingingAlarm {
        let settings = AppModel.shared.settings
        guard let w = settings.alarms.first(where: { $0.id == alarm.id }) else { return .init(id: alarm.id, title: "Alarm") }
        let ringsAt = PhoneBackupAlarms.ringTime(w, delay: PhoneBackupAlarms.delay(of: w, in: settings.phoneBackupDelays))
        return .init(id: alarm.id, title: w.title.ifEmpty("Alarm"), ringsAt: alarm.state == .countdown ? ringsAt : nil)
    }

    /// In front, the app shows the alarm itself: ringing (with sound) or counting down (an I'm Up alert).
    private func update(_ alarm: Alarm?) {
        let app = AppModel.shared
        guard let alarm, UIApplication.shared.applicationState == .active else {
            if app.ringingPhoneAlarm != nil { app.ringingPhoneAlarm = nil; stopSound() }
            return
        }
        let next = model(alarm)
        guard app.ringingPhoneAlarm != next else { return }
        log.info("PhoneAlarm", "backup alarm \(next.ringsAt == nil ? "ringing" : "counting down") (\(next.title))")
        app.ringingPhoneAlarm = next
        if next.ringsAt == nil { startSound() } else { stopSound() }
    }

    func stop(_ id: UUID) {
        try? AlarmManager.shared.stop(id: id)
        AppModel.shared.ringingPhoneAlarm = nil
        stopSound()
    }

    private func startSound() {
        try? AVAudioSession.sharedInstance().setCategory(.playback) // also ignores the silent switch
        try? AVAudioSession.sharedInstance().setActive(true)
        player = try? AVAudioPlayer(data: FindPhone.beep())
        player?.numberOfLoops = -1
        player?.play()
    }

    private func stopSound() {
        guard player != nil else { return }
        player?.stop()
        player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
