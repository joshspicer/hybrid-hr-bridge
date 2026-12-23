import Foundation

/// Something the watch told us without being asked (3dda0006, heart rate, battery).
/// Sources: FossilWatchAdapter.handleBackgroundCharacteristic, FossilHRWatchAdapter.handleBackgroundCharacteristic
/// and handleHeartRateCharacteristic.
public enum WatchEvent: Sendable, Equatable {
    /// `[?][02][syncId]` — periodic heartbeat.
    case heartbeat(syncId: UInt8)
    /// `[?][08][index]...[button<<4 @9]` (12 bytes) — a button bound to "forward to phone".
    case buttonPress(button: Int, index: UInt8)
    /// `[?][05][?][action]` (4 bytes) — music control or multi-press button.
    case music(MusicWatchCommand)
    case multiButtonPress(action: UInt8)
    /// `[?][04]...[7]=0/1` — accept (0) / reject (1) an incoming call.
    case call(accept: Bool)
    /// `[?][04]...[7]=2` — notification dismissed on the watch; id is u32 at offset 3.
    case dismissNotification(id: UInt32)
    /// `[?][04][?][callId]...[7]=3,[8]=choice` — quick reply chosen.
    case quickReply(callId: UInt8, choice: UInt8)
    /// `[?][01][eventId][json]` — a JSON request (`{"req":{"id":N, ...}}`).
    case request(WatchRequest)
    /// `[?][0F][count]` + count × `[0C][state][time u32][days][minute][hour][tag u32]` — the watch's alarm log,
    /// resent whole when an alarm starts or stops ringing. Not handled by Gadgetbridge; decoded from a real
    /// watch (fw VA0.0.3.0r.v21): see `AlarmLogEntry`.
    case alarmLog([AlarmLogEntry])
    /// `[02][01][eventId]{"res":{…}}` — the watch answering something rather than asking. Seen on hardware
    /// as `{"res":{"master._.config.resp":{}}}` right after connecting. Gadgetbridge ignores these too (it
    /// only handles "req").
    case watchReply(String)
    /// `[01][06][seq]` + `[len]` × `[action][minor][major]` — the watch asks the phone to sync files (action 0 = get):
    /// on hardware, 02FF (hardware log) and 01FF (activity). Fossil BLE SDK `BackgroundSyncEvent`.
    case backgroundSync(seq: UInt8, handles: [UInt16])
    case heartRate(Int)
    case battery(percent: Int)
    case unknown(Characteristic, Data)

    public static func parse(_ n: WatchNotification) -> WatchEvent? {
        let v = Data(n.value)
        switch n.characteristic {
        case .heartRate:
            // FossilHRWatchAdapter: `int heartRate = value[1]` (standard 2a37 with 8-bit HR format).
            guard v.count >= 2 else { return nil }
            return .heartRate(Int(v[1]))
        case .batteryLevel:
            guard let b = v.first else { return nil }
            return .battery(percent: Int(b))
        case .events:
            return parseEvent(v)
        default:
            return .unknown(n.characteristic, v)
        }
    }

    static func parseEvent(_ v: Data) -> WatchEvent? {
        guard v.count >= 2 else { return .unknown(.events, v) }
        switch v[1] {
        case 0x01:
            guard v.count > 3, let req = WatchRequest(eventId: v[2], json: v.subdata(in: 3..<v.count)) else {
                if v.count > 3, let text = String(data: v.subdata(in: 3..<v.count), encoding: .utf8),
                   let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], json["res"] != nil {
                    return .watchReply(text)
                }
                return .unknown(.events, v)
            }
            return .request(req)
        case 0x02:
            return .heartbeat(syncId: v.count > 2 ? v[2] : 0)
        case 0x04:
            guard v.count > 7 else { return .unknown(.events, v) }
            switch v[7] {
            case 0x00, 0x01: return .call(accept: v[7] == 0x00)
            case 0x02: return .dismissNotification(id: v.u32LE(at: 3))
            case 0x03 where v.count > 8: return .quickReply(callId: v[3], choice: v[8])
            default: return .unknown(.events, v)
            }
        case 0x05:
            guard v.count == 4 else { return .unknown(.events, v) }
            if let cmd = MusicWatchCommand(rawValue: v[3]) { return .music(cmd) }
            return .multiButtonPress(action: v[3])
        case 0x06:
            // Chains of `len` bytes, each a run of 3-byte frames (BackgroundSyncEvent.Companion).
            var handles: [UInt16] = [], i = 3
            while i < v.count {
                let end = i + 1 + Int(v.byte(i))
                guard end <= v.count, (end - i - 1) % 3 == 0 else { return .unknown(.events, v) }
                handles += stride(from: i + 1, to: end, by: 3).map { UInt16(v.byte($0 + 2)) << 8 | UInt16(v.byte($0 + 1)) }
                i = end
            }
            return handles.isEmpty ? .unknown(.events, v) : .backgroundSync(seq: v.byte(2), handles: handles)
        case 0x0F:
            return AlarmLogEntry.parseLog(v).map(WatchEvent.alarmLog) ?? .unknown(.events, v)
        case 0x08:
            guard v.count == 12 else { return .unknown(.events, v) }
            return .buttonPress(button: Int(v[9] >> 4), index: v[2])
        default:
            return .unknown(.events, v)
        }
    }
}

/// A JSON request sent by a watch app. The watch expects a `{"res":{"id":N,...}}` answer for most of them.
public struct WatchRequest: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case ringMyPhone(on: Bool)
        case weather
        case chanceOfRain
        case uvIndex
        case commute(destination: String, action: String)
        case appStatus
        case workout(state: String, type: String)
        case customMenu(String)
        case other
    }

    public let eventId: UInt8
    public let id: Int
    public let kind: Kind
    /// The raw `req` object, re-serialised (sorted keys), for display / custom handlers.
    public let rawJSON: String

    public init?(eventId: UInt8, json: Data) {
        // Strip trailing NULs some firmwares append.
        var json = json
        while json.last == 0 { json.removeLast() }
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let req = root["req"] as? [String: Any] else { return nil }
        self.eventId = eventId
        id = (req["id"] as? NSNumber)?.intValue ?? 0
        rawJSON = (try? JSONSerialization.data(withJSONObject: req, options: [.sortedKeys]))
            .map { String(decoding: $0, as: UTF8.self) } ?? ""

        // Same precedence as the if/else chain in FossilHRWatchAdapter.handleBackgroundCharacteristic.
        if let ring = req["ringMyPhone"] as? [String: Any] {
            kind = .ringMyPhone(on: (ring["action"] as? String) == "on")
        } else if req["weatherInfo"] != nil || req["weatherApp._.config.locations"] != nil {
            kind = .weather
        } else if req["widgetChanceOfRain._.config.info"] != nil {
            kind = .chanceOfRain
        } else if req["widgetUV._.config.info"] != nil {
            kind = .uvIndex
        } else if let c = req["commuteApp._.config.commute_info"] as? [String: Any] {
            kind = .commute(destination: c["dest"] as? String ?? "", action: c["action"] as? String ?? "")
        } else if req["master._.config.app_status"] != nil {
            kind = .appStatus
        } else if let w = req["workoutApp"] as? [String: Any] {
            kind = .workout(state: w["state"] as? String ?? "", type: w["type"] as? String ?? "")
        } else if let m = req["custom_menu"] as? String {
            kind = .customMenu(m)
        } else {
            kind = .other
        }
    }
}

/// One alarm event from the watch's log (`WatchEvent.alarmLog`). Observed on a Gen 6 Hybrid
/// (fw VA0.0.3.0r.v21) with one-shot alarms set at 15:17 and 15:24:
///   at 15:17:01  `0c 00 ec78206b ff 11 0f 97f151dc`   time 1797290220 = 15:17 PST, days ff (one-shot), minute 17, hour 15
///   at 15:20:01  `0c 02 …same…`                          left ringing: stopped by itself after 3 minutes
///   at 15:24:02  `0c 00 907a206b ff 18 0f 5c47054e`
///   at 15:24:13  `0c 02 …same…`                          stopped with a button press
/// days/minute/hour use the alarm file's encoding (`WatchAlarm`). The tag seems to identify the alarm.
public struct AlarmLogEntry: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case ringing, stopped, other(UInt8)
        init(_ raw: UInt8) { self = raw == 0 ? .ringing : raw == 2 ? .stopped : .other(raw) }
    }
    public let state: State
    /// When the alarm was due (Unix seconds).
    public let time: Date
    public let hour: Int
    public let minute: Int
    public let tag: UInt32

    /// `[01][0F][n][len=12][entry]…` The entries run to the end of the packet. Byte 2 is not always the
    /// entry count: after the watch restarted it resent all 4 entries with byte 2 = 1 (hardware, 2026-12-14).
    static func parseLog(_ v: Data) -> [AlarmLogEntry]? {
        guard v.count > 3 else { return nil }
        var entries: [AlarmLogEntry] = [], i = 3
        while i < v.count {
            let length = Int(v.byte(i))
            guard length == 12, i + 1 + length <= v.count else { return nil }
            let e = v.subdata(in: (v.startIndex + i + 1)..<(v.startIndex + i + 1 + length))
            entries.append(AlarmLogEntry(state: State(e.byte(0)), time: Date(timeIntervalSince1970: TimeInterval(e.u32LE(at: 1))),
                                         hour: Int(e.byte(7)), minute: Int(e.byte(6)), tag: e.u32LE(at: 8)))
            i += 1 + length
        }
        return i == v.count ? entries : nil
    }
}

/// One readable line per event for the trace (`[Event] …`).
extension WatchEvent: CustomStringConvertible {
    public var description: String {
        switch self {
        case .heartbeat(let id): "heartbeat \(id)"
        case .buttonPress(let button, let index): "button \(button) pressed (#\(index))"
        case .music(let cmd): "music \(cmd)"
        case .multiButtonPress(let action): "multi-press \(action)"
        case .watchReply(let json): "reply \(json)"
        case .backgroundSync(_, let handles): "asks to sync \(handles.map { String(format: "%04X", $0) }.joined(separator: ", "))"
        case .call(let accept): accept ? "call accepted" : "call rejected"
        case .dismissNotification(let id): "notification \(id) dismissed"
        case .quickReply(let callId, let choice): "quick reply \(choice) for call \(callId)"
        case .request(let req): "request #\(req.id) \(req.rawJSON)"
        case .alarmLog(let log):
            "alarm log: " + log.map { String(format: "%d:%02d ", $0.hour, $0.minute) + "\($0.state)" }.joined(separator: ", ")
        case .heartRate(let bpm): "heart rate \(bpm)"
        case .battery(let pct): "battery \(pct)%"
        case .unknown(let c, let d): "unknown \(c): \(d.hex)"
        }
    }
}
