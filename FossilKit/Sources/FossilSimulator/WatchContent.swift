import Foundation
import FossilKit

/// The simulated watch's "file system" and what it does with uploaded files.
struct WatchContent {
    /// Majors the HR only transfers encrypted (configuration, activity).
    static let encryptedMajors: Set<UInt8> = [0x01, 0x08]

    /// File versions advertised in DEVICE_INFO (values seen on Hybrid HR firmware 2.2x / 3.x).
    static let fileVersions: [UInt8: UInt16] = [
        0x00: 0x0003, 0x01: 0x0016, 0x02: 0x0001, 0x03: 0x0002, 0x04: 0x0002, 0x05: 0x0002, 0x06: 0x0003,
        0x07: 0x0002, 0x08: 0x0002, 0x09: 0x0003, 0x0A: 0x0003, 0x0B: 0x0002, 0x0C: 0x0003, 0x0E: 0x0002,
        0x0F: 0x0002, 0x10: 0x0002,
    ]

    let state: SimulatedWatchState
    var apps: [(name: String, version: (UInt8, UInt8), handle: UInt8, wapp: Data?)] = [
        ("commuteApp", (2, 5), 0x01, nil), ("launcherApp", (3, 9), 0x02, nil), ("musicApp", (3, 13), 0x03, nil),
        ("notificationsPanelApp", (3, 7), 0x04, nil), ("ringPhoneApp", (3, 8), 0x05, nil),
        ("settingApp", (3, 13), 0x06, nil), ("stopwatchApp", (3, 8), 0x07, nil), ("timerApp", (3, 9), 0x08, nil),
        ("weatherApp", (3, 11), 0x09, nil), ("wellnessApp", (3, 16), 0x0A, nil), ("DefaultWatchface", (1, 0), 0x0B, nil),
    ]
    var config: [UInt16: Data] = [
        0x02: Data([0x6A, 0x0E, 0, 0]),          // 3690 steps
        0x03: Data([0x10, 0x27, 0, 0]),          // goal 10000
        0x0A: Data([75]),                        // vibration
        0x0D: Data([0x6C, 0x0F, 87]),            // 3948 mV, 87 %
        0x0E: Data([0x01]),
        0x10: Data([0x08, 0, 0, 0]),
    ]
    var pendingActivityMinutes = 90
    var lastActivityEnd = Int(Date().timeIntervalSince1970) - 90 * 60
    let activityHandle = WatchFileHandle(major: 0x01, minor: 0x01)

    init(state: SimulatedWatchState) { self.state = state }

    var batteryPercent: Int { Int(config[0x0D]?.byte(2) ?? 87) }

    // MARK: Reads

    func resolve(major: UInt8) -> WatchFileHandle? {
        switch major {
        case 0x01: return pendingActivityMinutes > 0 ? activityHandle : nil
        case 0x08: return .configuration
        case 0x15: return .appCode
        case 0x0B: return .deviceInfo
        default: return nil
        }
    }

    func file(for handle: WatchFileHandle) -> Data? {
        switch handle {
        case .deviceInfo: return wrap(deviceInfo(), handle)
        case .appCode: return wrap(appList(), handle)
        case .configuration: return wrap(configFile(), handle)
        // A real watch serves back what it was sent, and has no alarm file at all after a restart.
        case .alarms: return state.snapshot.alarmsFile.map { wrap($0, handle) }
        case activityHandle: return pendingActivityMinutes > 0 ? activityFile() : nil
        default:
            if handle.major == 0x15, let app = apps.first(where: { $0.handle == handle.minor }) { return app.wapp }
            return nil
        }
    }

    private func wrap(_ payload: Data, _ handle: WatchFileHandle) -> Data {
        FileContainer.wrap(payload, handle: handle, version: Self.fileVersions[handle.major] ?? 2)
    }

    /// GetDeviceInfoRequest items: 0x0A supported file versions, 0x0E security version.
    private func deviceInfo() -> Data {
        var w = ByteWriter()
        var versions = ByteWriter()
        for (major, v) in Self.fileVersions.sorted(by: { $0.key < $1.key }) { versions.u8(major); versions.u16(v) }
        w.u16(0x0A); w.u8(UInt8(versions.count)); w.bytes(versions.data)
        w.u16(0x0E); w.u8(2); w.bytes([0x01, 0x02])
        return w.data
    }

    /// Mirror of ApplicationsListRequest.handleFileData.
    private func appList() -> Data {
        var w = ByteWriter()
        for app in apps {
            let name = Array(app.name.utf8)
            var entry = ByteWriter()
            entry.u8(0)
            entry.u8(UInt8(name.count + 1))
            entry.bytes(name); entry.u8(0)
            entry.u8(app.handle)
            entry.u32(app.wapp.map { CRC32.checksum($0) } ?? CRC32.checksum(app.name))
            entry.u8(app.version.0); entry.u8(app.version.1)
            entry.u8(0); entry.u8(0)
            w.u16(UInt16(entry.count)); w.bytes(entry.data)
        }
        return w.data
    }

    private func configFile() -> Data {
        var w = ByteWriter()
        for (id, content) in config.sorted(by: { $0.key < $1.key }) { w.u16(id); w.u8(UInt8(content.count)); w.bytes(content) }
        return w.data
    }

    /// Synthetic version-22 HR-variant activity file that ActivityFileParser accepts:
    /// header (timestamp @8, offset @12, file id @16), stream from byte 52, CRC trailer.
    func activityFile() -> Data {
        var w = ByteWriter()
        w.u16(activityHandle.rawValue); w.u16(22); w.u32(0)
        w.u32(UInt32(lastActivityEnd)); w.i16(Int16(TimeZone.current.secondsFromGMT() / 60)); w.u16(0)
        w.u16(0x0042)
        w.bytes([UInt8](repeating: 0, count: 52 - w.count))
        for minute in 0..<pendingActivityMinutes {
            let steps = UInt8(min(254, (minute % 30 < 10 ? 60 + (minute * 7) % 50 : (minute * 3) % 12) & 0xFE))
            let hr = UInt8(62 + (minute * 13) % 40)
            let calories = UInt8(1 + steps / 40) | (steps > 50 ? 0x40 : 0)
            if minute == 0 {
                // CE [wear] E2 04 [timestamp u32][duration u16][offset u16] then the first sample
                w.bytes([0xCE, 0x88, 0xE2, 0x04]); w.u32(UInt32(lastActivityEnd)); w.u16(0); w.u16(0)
                w.bytes([steps, 0x01, hr, calories])
            } else {
                // CE [wear] [lo][hi][hr][cal] — next byte must be a marker (elemValidFlags)
                w.bytes([0xCE, 0x88, steps, 0x01, hr, calories])
            }
        }
        if pendingActivityMinutes % 5 == 0 { w.bytes([0xD6, 0x00, 97]) } // a SpO2 sample
        w.bytes([0xCF, 0x80]) // terminating marker so the last sample's look-ahead sees a valid flag
        w.u32(CRC32C.checksum(w.data.dropFirst(12)))
        return w.data
    }

    // MARK: Writes

    /// Validates and applies an uploaded file. Returns the status the watch acks with.
    mutating func store(_ file: Data, handle: WatchFileHandle, encrypted: Bool) -> ResultCode {
        // Raw uploads: .wapp (handle 0x15FE inside the file) and JSON (0x05XX).
        if handle.major == 0x05 {
            let json = String(decoding: file, as: UTF8.self)
            state.log("JSON ← \(json)")
            applyJSON(json)
            return .success
        }
        if handle == .appCode {
            guard let wapp = try? WappFile(data: file) else {
                state.log("rejected .wapp: invalid")
                return .verificationFail
            }
            install(wapp, data: file)
            return .success
        }
        guard file.count >= 16 else { return .verificationFail }
        let version = file.u16LE(at: 2)
        let expectedVersion: UInt16 = encrypted ? 2 : (Self.fileVersions[handle.major] ?? 2)
        let payload = file.subdata(in: 12..<(file.count - 4))
        guard file.u16LE(at: 0) == handle.rawValue, version == expectedVersion,
              Int(file.u32LE(at: 8)) == payload.count,
              file.u32LE(at: file.count - 4) == CRC32C.checksum(payload) else {
            state.log(String(format: "rejected %@: version %d (want %d) or CRC32C mismatch → VERIFICATION_FAIL", "\(handle)", version, expectedVersion))
            return .verificationFail
        }
        if Self.encryptedMajors.contains(handle.major) && !encrypted { return .verificationFail }
        apply(payload, handle: handle)
        return .success
    }

    mutating func delete(_ handle: WatchFileHandle) -> Bool {
        if handle == activityHandle {
            lastActivityEnd += pendingActivityMinutes * 60
            pendingActivityMinutes = 0
            state.log("activity file deleted")
            return true
        }
        if handle.major == 0x15, let i = apps.firstIndex(where: { $0.handle == handle.minor }) {
            let name = apps[i].name
            apps.remove(at: i)
            state.update { $0.installedApps[name] = nil }
            state.log("uninstalled \(name)")
            return true
        }
        return false
    }

    private mutating func install(_ wapp: WappFile, data: Data) {
        let name = wapp.identifier
        let handle = apps.first(where: { $0.name == name })?.handle ?? ((apps.map(\.handle).max() ?? 0) &+ 1)
        apps.removeAll { $0.name == name }
        apps.append((name, (wapp.versionMajor, wapp.versionMinor), handle, data))
        state.update { $0.installedApps[name] = data }
        state.log("installed \(name) \(wapp.version) (\(data.count) bytes) as 0x15\(String(format: "%02X", handle))")
    }

    private mutating func apply(_ payload: Data, handle: WatchFileHandle) {
        switch handle {
        case .configuration:
            for item in ConfigItem.parse(payload) { config[item.id] = item.content }
            state.update { $0.config = self.config }
            state.log("configuration ← \(ConfigItem.parse(payload).map { String(format: "0x%02X", $0.id) }.joined(separator: ","))")
        case .notificationPlay:
            let n = NotificationDecoder.decode(payload)
            state.update { $0.lastNotification = n }
            state.log("notification ← \(n.map { "\($0.title) / \($0.sender): \($0.message)" } ?? payload.hex)")
        case .musicInfo:
            let m = NotificationDecoder.decodeMusic(payload)
            state.update { $0.musicInfo = m }
            state.log("music ← \(m.map { "\($0.artist) – \($0.title)" } ?? "?")")
        case .alarms: state.update { $0.alarmsFile = payload }; state.log("alarms ← \(payload.count) bytes")
        case .notificationFilter: state.update { $0.notificationFilters = payload }; state.log("notification filters ← \(payload.count) bytes")
        case .assetNotificationImages: state.update { $0.notificationIcons = payload }; state.log("notification icons ← \(payload.count) bytes")
        case .replyMessages: state.update { $0.quickReplies = payload }; state.log("quick replies ← \(payload.count) bytes")
        case .assetBackgroundImages: state.update { $0.backgroundAssets = payload }; state.log("background assets ← \(payload.count) bytes")
        default: state.log("stored \(handle) (\(payload.count) bytes)")
        }
    }

    private func applyJSON(_ json: String) {
        state.update { $0.json.append(json) }
        guard let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let set = ((obj["push"] ?? obj["res"]) as? [String: Any])?["set"] as? [String: Any] else { return }
        if let theme = set["themeApp._.config.selected_theme"] as? String {
            state.update { $0.activeWatchface = theme }
        }
    }
}

/// Inverse of NotificationPayload.build / MusicInfo.encode, for display.
enum NotificationDecoder {
    static func decode(_ p: Data) -> (title: String, sender: String, message: String)? {
        // [total u16][10][type][flags][4][4][titleLen][senderLen][msgLen][msgId u32][pkgCRC u32][title][sender][msg]
        guard p.count >= 21 else { return nil }
        let tl = Int(p[7]), sl = Int(p[8]), ml = Int(p[9])
        let start = 18
        guard p.count >= start + tl + sl + ml else { return nil }
        func str(_ o: Int, _ l: Int) -> String { String(decoding: p.subdata(in: o..<(o + l)).prefix { $0 != 0 }, as: UTF8.self) }
        return (str(start, tl), str(start + tl, sl), str(start + tl + sl, ml))
    }

    static func decodeMusic(_ p: Data) -> (artist: String, album: String, title: String)? {
        guard p.count >= 8 else { return nil }
        let tl = Int(p[3]), arl = Int(p[4]), all = Int(p[5])
        guard p.count >= 8 + tl + arl + all else { return nil }
        func str(_ o: Int, _ l: Int) -> String { String(decoding: p.subdata(in: o..<(o + l)).prefix { $0 != 0 }, as: UTF8.self) }
        return (str(8 + tl, arl), str(8 + tl + arl, all), str(8, tl))
    }
}
