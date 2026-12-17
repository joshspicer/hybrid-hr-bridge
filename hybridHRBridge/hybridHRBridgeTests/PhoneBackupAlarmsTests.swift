import Foundation
import Testing
import FossilKit
@testable import hybridHRBridge

/// The iPhone backup alarm's delay and ring time (PhoneBackupAlarms).
struct PhoneBackupAlarmsTests {
    private func alarm(_ h: Int, _ m: Int) -> WatchAlarm {
        WatchAlarm(hour: h, minute: m)
    }

    private func clock(_ h: Int, _ m: Int) -> String {
        Calendar.current.date(from: DateComponents(hour: h, minute: m))!.formatted(date: .omitted, time: .shortened)
    }

    @Test func delayDefaultsToFiveMinutes() {
        let a = alarm(6, 45)
        #expect(PhoneBackupAlarms.delay(of: a, in: [:]) == 5)
        #expect(PhoneBackupAlarms.delay(of: a, in: [a.id.uuidString: 0]) == 0)
        #expect(PhoneBackupAlarms.delay(of: a, in: [a.id.uuidString: -3]) == 0)
    }

    @Test func ringTimeAddsTheDelay() {
        #expect(PhoneBackupAlarms.ringTime(alarm(6, 45), delay: 5) == clock(6, 50))
        #expect(PhoneBackupAlarms.ringTime(alarm(6, 58), delay: 5) == clock(7, 3))
        #expect(PhoneBackupAlarms.ringTime(alarm(23, 58), delay: 5) == clock(0, 3)) // past midnight
        #expect(PhoneBackupAlarms.ringTime(alarm(7, 0), delay: 0) == clock(7, 0))
    }

    @Test func delayChoicesIncludeTheDefault() {
        #expect(PhoneBackupAlarms.delayChoices.contains(PhoneBackupAlarms.defaultDelay))
        #expect(PhoneBackupAlarms.delayChoices.first == 0)
    }
}
