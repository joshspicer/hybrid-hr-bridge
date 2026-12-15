import Foundation

/// An app or watchface installed on the watch. Source: ApplicationInformation.java
public struct InstalledApp: Equatable, Identifiable, Hashable, Sendable {
    public var name: String
    public var version: String
    public var hash: UInt32
    /// Minor part of the APP_CODE handle (0x15XX) — needed to delete it.
    public var fileHandle: UInt8

    public var id: String { name }

    /// Gadgetbridge's heuristic: names ending in "App" are apps, everything else is a watchface.
    public var isWatchface: Bool { !name.hasSuffix("App") }

    public var handle: WatchFileHandle { WatchFileHandle(major: WatchFileHandle.appCode.major, minor: fileHandle) }

    public init(name: String, version: String, hash: UInt32, fileHandle: UInt8) {
        self.name = name; self.version = version; self.hash = hash; self.fileHandle = fileHandle
    }

    /// Parses the APP_CODE listing. Source: ApplicationsListRequest.handleFileData
    public static func parseList(_ file: Data) throws -> [InstalledApp] {
        var r = ByteReader(file, position: 12)
        var apps: [InstalledApp] = []
        while r.remaining > 4 {
            _ = try r.u16()              // packet length
            _ = try r.u8()
            let nameLength = Int(try r.u8()) - 1
            let name = String(decoding: try r.bytes(max(0, nameLength)), as: UTF8.self)
            _ = try r.u8()               // NUL
            let handle = try r.u8()
            let hash = try r.u32()
            let major = try r.u8(), minor = try r.u8()
            _ = try r.u8(); _ = try r.u8()
            apps.append(InstalledApp(name: name, version: "\(major).\(minor)", hash: hash, fileHandle: handle))
        }
        return apps.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    /// Latest known stock app versions (QHybridConstants.KNOWN_WAPP_VERSIONS).
    public static let knownStockVersions: [String: String] = [
        "buddyChallengeApp": "2.10", "commuteApp": "2.5", "launcherApp": "3.9", "musicApp": "3.13",
        "notificationsPanelApp": "3.7", "ringPhoneApp": "3.8", "settingApp": "3.13", "stopwatchApp": "3.8",
        "timerApp": "3.9", "weatherApp": "3.11", "wellnessApp": "3.16", "AlexaApp": "3.11", "navigationApp": "1.1",
    ]
}
