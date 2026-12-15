import Foundation
import AlarmKit
import AppIntents

// Shared by the app and the BackupAlarmWidget extension (both targets build this folder): the alarm's
// metadata type has to be the same in both for the Live Activity to find its view, and the Stop button's
// intent runs in the app. Pattern from Apple's AlarmKit sample, "Scheduling an alarm with AlarmKit"
// (developer.apple.com/documentation/alarmkit/scheduling-an-alarm-with-alarmkit).

/// What the escalating backup alarm's Live Activity shows besides the countdown.
@available(iOS 26.0, *)
nonisolated struct BackupAlarmMetadata: AlarmMetadata {
    var title: String
    /// "7:05": when the iPhone will ring if nobody taps I'm Up.
    var ringsAt: String
}

/// "I'm Up" on the countdown Live Activity: stops today's iPhone alarm. On a repeating alarm stop()
/// skips only this occurrence (checked on the iOS 26.3 simulator: the alarm went back to scheduled).
@available(iOS 26.0, *)
struct StopBackupAlarmIntent: LiveActivityIntent { // not nonisolated: @Parameter is a mutable stored property
    static let title: LocalizedStringResource = "Stop iPhone Backup Alarm"
    static let isDiscoverable = false

    @Parameter(title: "Alarm") var alarmID: String

    init() {}
    init(alarmID: UUID) { self.alarmID = alarmID.uuidString }

    func perform() async throws -> some IntentResult {
        if let id = UUID(uuidString: alarmID) { try AlarmManager.shared.stop(id: id) }
        return .result()
    }
}
