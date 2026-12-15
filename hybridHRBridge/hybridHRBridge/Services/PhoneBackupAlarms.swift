import Foundation
import AlarmKit
import SwiftUI
import AVFoundation
import UIKit
import FossilKit

/// Optional iPhone backup for watch alarms using AlarmKit (iOS 26+): the phone rings with a
/// system alarm UI at the same time the watch vibrates.
///
/// Approach follows the open-source Pebble app (coredevices/mobileapp, AlarmKitBridge.swift):
/// alert-only presentation (a countdown would need a widget extension), and because the system only
/// presents alarms while the app is in the background, the app shows its own alert in the foreground.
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

    /// Makes the scheduled iPhone alarms match the enabled watch alarms that have a backup.
    static func reconcile(_ alarms: [WatchAlarm], backups: Set<UUID>) {
        guard #available(iOS 26.0, *) else { return }
        PhoneAlarmScheduler.shared.request(alarms.filter { $0.enabled && backups.contains($0.id) })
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
    private struct Metadata: AlarmMetadata {}
    private var observing = false
    private var player: AVAudioPlayer?
    /// Titles by alarm id: alarm updates carry no attributes.
    private var titles: [UUID: String] = [:]
    /// Latest wanted list, applied one reconcile at a time (edits can arrive faster than AlarmKit calls finish,
    /// and interleaved cancel/schedule passes could otherwise schedule the same id twice).
    private var wanted: [WatchAlarm]?
    private var reconciling = false

    func request(_ alarms: [WatchAlarm]) {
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

    private func reconcile(_ wanted: [WatchAlarm]) async {
        let manager = AlarmManager.shared
        guard manager.authorizationState == .authorized else {
            if !wanted.isEmpty { log.warning("PhoneAlarm", "\(wanted.count) backup alarm(s) not scheduled: AlarmKit permission not granted") }
            return
        }
        let existing = (try? manager.alarms) ?? []
        // Leave a ringing alarm alone; replace everything else (AlarmKit alarms are per-app).
        for a in existing where a.state != .alerting { try? manager.cancel(id: a.id) }
        for w in wanted {
            do {
                try await schedule(w)
            } catch {
                log.error("PhoneAlarm", "couldn't schedule \(w.timeText): \(error.localizedDescription)")
            }
        }
        if !wanted.isEmpty || !existing.isEmpty {
            log.info("PhoneAlarm", "iPhone backup alarms: \(wanted.map(\.timeText).joined(separator: ", ").ifEmpty("none"))")
        }
    }

    private func schedule(_ w: WatchAlarm) async throws {
        let time = Alarm.Schedule.Relative.Time(hour: w.hour, minute: w.minute)
        let weekdays: [Locale.Weekday] = [.sunday, .monday, .tuesday, .wednesday, .thursday, .friday, .saturday]
        let repeats: Alarm.Schedule.Relative.Recurrence = w.repeatWeekdays.isEmpty
            ? .never : .weekly(w.repeatWeekdays.sorted().map { weekdays[$0 - 1] })
        let title = w.title.isEmpty ? "Alarm" : w.title
        let alert = AlarmPresentation.Alert(
            title: LocalizedStringResource(stringLiteral: title),
            stopButton: AlarmButton(text: "Stop", textColor: .white, systemImageName: "stop.fill"))
        let attributes = AlarmAttributes<Metadata>(presentation: AlarmPresentation(alert: alert), tintColor: .orange)
        let configuration = AlarmManager.AlarmConfiguration<Metadata>.alarm(schedule: .relative(.init(time: time, repeats: repeats)),
                                                                            attributes: attributes)
        _ = try await AlarmManager.shared.schedule(id: w.id, configuration: configuration)
        titles[w.id] = title
    }

    // MARK: Foreground presentation

    func observe() {
        guard !observing else { return }
        observing = true
        Task {
            for await alarms in AlarmManager.shared.alarmUpdates {
                let ringing = alarms.first { $0.state == .alerting }
                if let ringing { log.info("PhoneAlarm", "backup alarm ringing (\(titles[ringing.id] ?? "alarm"))") }
                update(ringing)
            }
        }
    }

    private func update(_ ringing: Alarm?) {
        let model = AppModel.shared
        guard let ringing, UIApplication.shared.applicationState == .active else {
            if model.ringingPhoneAlarm != nil { model.ringingPhoneAlarm = nil; stopSound() }
            return
        }
        guard model.ringingPhoneAlarm?.id != ringing.id else { return }
        model.ringingPhoneAlarm = .init(id: ringing.id, title: titles[ringing.id] ?? model.settings.alarms.first { $0.id == ringing.id }?.title ?? "Alarm")
        startSound()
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
