import Foundation

/// A watch alarm. Source: requests/fossil/alarm/Alarm.java, AlarmsSetRequest.java
public struct WatchAlarm: Equatable, Codable, Identifiable, Sendable {
    public var id = UUID()
    public var hour: Int
    public var minute: Int
    /// Days to repeat on; empty = one-shot. Uses Calendar weekday numbering 1 = Sunday … 7 = Saturday.
    public var repeatWeekdays: Set<Int>
    public var title: String
    public var message: String
    public var enabled: Bool
    /// For one-shot alarms: when it will ring (set when it is enabled). The watch has no on/off state
    /// for alarms, so the app disables a one-shot itself once this has passed and re-syncs the list.
    public var oneShotDate: Date?

    /// Gadgetbridge: QHybridCoordinator.getAlarmSlotCount → 5 for alarm-capable Fossil watches.
    public static let maxActive = 5

    public init(hour: Int, minute: Int, repeatWeekdays: Set<Int> = [], title: String = "Alarm", message: String = "", enabled: Bool = true) {
        self.hour = hour; self.minute = minute; self.repeatWeekdays = repeatWeekdays
        self.title = title; self.message = message; self.enabled = enabled
    }

    /// The next time this alarm rings at or after `date` (nil if disabled).
    public func nextFire(after date: Date, calendar: Calendar = .current) -> Date? {
        guard enabled else { return nil }
        if repeatWeekdays.isEmpty {
            if let d = oneShotDate { return d >= date ? d : nil }
            return calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: minute), matchingPolicy: .nextTime)
        }
        return repeatWeekdays.compactMap {
            calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: minute, weekday: $0), matchingPolicy: .nextTime)
        }.min()
    }

    /// "07:30", localized to the user's 12/24-hour preference.
    public var timeText: String {
        let c = DateComponents(calendar: .current, hour: hour, minute: minute)
        return c.date.map { $0.formatted(date: .omitted, time: .shortened) } ?? String(format: "%02d:%02d", hour, minute)
    }

    /// Gadgetbridge's own alarm repetition is a bitmask Monday=bit0 … Sunday=bit6, which it rotates
    /// (`(rep << 1) | ((rep >> 6) & 1)`) into the watch's Sunday=bit0 … Saturday=bit6 layout.
    var watchDayMask: UInt8 {
        var mask: UInt8 = 0
        for weekday in repeatWeekdays where (1...7).contains(weekday) { mask |= 1 << UInt8(weekday - 1) }
        return mask
    }

    /// 3-byte time record: [days | 0x80 (or 0xFF for one-shot)][minute | 0x80 if repeating][hour]
    var timeBytes: [UInt8] {
        let repeating = !repeatWeekdays.isEmpty
        let first: UInt8 = repeating ? 0x80 | watchDayMask : 0xFF
        var second = UInt8(minute & 0x7F)
        if repeating { second |= 0x80 }
        return [first, second, UInt8(hour)]
    }

    /// Builds the ALARMS file payload. `fileVersion` comes from DEVICE_INFO; version 3 is the format
    /// with titles and messages (every Hybrid HR firmware seen so far).
    public static func encode(_ alarms: [WatchAlarm], fileVersion: UInt16) -> Data {
        let active = Array(alarms.filter(\.enabled).prefix(maxActive))
        var w = ByteWriter()
        guard fileVersion == 0x03 else {
            for a in active { w.bytes(a.timeBytes) }
            return w.data
        }
        for a in active {
            let label = Array(String((a.title.isEmpty ? "---" : a.title).prefix(15)).utf8)
            let message = Array(String((a.message.isEmpty ? "---" : a.message).prefix(50)).utf8)
            let size = 17 + label.count + message.count
            w.u8(0x00)
            w.u16(UInt16(size - 3))
            w.u8(0x00); w.u16(3); w.bytes(a.timeBytes)
            w.u8(0x01); w.u16(UInt16(label.count + 1)); w.bytes(label); w.u8(0)
            w.u8(0x02); w.u16(UInt16(message.count + 1)); w.bytes(message); w.u8(0)
        }
        return w.data
    }
}
