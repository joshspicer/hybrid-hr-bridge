import XCTest
@testable import FossilKit

final class AlarmTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    /// Wednesday 2026-12-16 08:00 UTC
    private var wednesday8am: Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 8))! }

    func testRepeatingNextFireSkipsToNextSelectedDay() {
        // Mon(2) and Fri(6) at 07:30 → from Wed 08:00 the next is Fri 07:30.
        let a = WatchAlarm(hour: 7, minute: 30, repeatWeekdays: [2, 6])
        let next = a.nextFire(after: wednesday8am, calendar: cal)
        XCTAssertEqual(next, cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 7, minute: 30)))
    }

    func testOneShotUsesStampedDateAndExpires() {
        var a = WatchAlarm(hour: 6, minute: 0)
        XCTAssertEqual(a.nextFire(after: wednesday8am, calendar: cal),
                       cal.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 6)))
        a.oneShotDate = cal.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 7))
        XCTAssertNil(a.nextFire(after: wednesday8am, calendar: cal), "already rang")
        a.enabled = false
        a.oneShotDate = nil
        XCTAssertNil(a.nextFire(after: wednesday8am, calendar: cal))
    }

    func testOnlyFiveAlarmsAreSent() {
        let alarms = (0..<7).map { WatchAlarm(hour: $0, minute: 0, repeatWeekdays: [1]) }
        // Old 3-byte format: 3 bytes per alarm.
        XCTAssertEqual(WatchAlarm.encode(alarms, fileVersion: 2).count, 3 * WatchAlarm.maxActive)
    }

    func testDayMaskMatchesGadgetbridgeRotation() {
        // Gadgetbridge repetition Mon=1…Sun=64, rotated: (rep << 1) | ((rep >> 6) & 1)
        let gbMondayFridaySunday = 1 | 16 | 64
        let rotated = UInt8(truncatingIfNeeded: (gbMondayFridaySunday << 1) | ((gbMondayFridaySunday >> 6) & 1))
        let ours = WatchAlarm(hour: 7, minute: 0, repeatWeekdays: [2, 6, 1])
        // GB leaves Sunday in bit 7 as well; Alarm.getData() ORs in 0x80, so only bits 0–6 matter.
        XCTAssertEqual(ours.watchDayMask, rotated & 0x7F)
        XCTAssertEqual(ours.timeBytes[0], 0x80 | rotated)
    }

    func testDecodingOldSettingsWithoutNewField() throws {
        let json = #"{"id":"6C1C3E8B-5C4F-4D3E-9E54-0F7B9A7C1A11","hour":7,"minute":0,"repeatWeekdays":[2],"title":"A","message":"","enabled":true}"#
        let a = try JSONDecoder().decode(WatchAlarm.self, from: Data(json.utf8))
        XCTAssertNil(a.oneShotDate)
    }
}
