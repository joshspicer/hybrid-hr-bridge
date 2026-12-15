import Foundation

/// 16-bit file handle: `(major << 8) | minor`.
/// Source: requests/fossil/file/WatchFileHandle.java
public struct WatchFileHandle: Hashable, Sendable, CustomStringConvertible {
    public let rawValue: UInt16

    public init(_ rawValue: UInt16) { self.rawValue = rawValue }
    public init(major: UInt8, minor: UInt8) { rawValue = (UInt16(major) << 8) | UInt16(minor) }

    public var major: UInt8 { UInt8(rawValue >> 8) }
    public var minor: UInt8 { UInt8(rawValue & 0xFF) }

    public static let otaFile = WatchFileHandle(major: 0x00, minor: 0x00)
    public static let activityFile = WatchFileHandle(major: 0x01, minor: 0x00)
    public static let hardwareLogFile = WatchFileHandle(major: 0x02, minor: 0x00)
    public static let fontFile = WatchFileHandle(major: 0x03, minor: 0x00)
    public static let musicInfo = WatchFileHandle(major: 0x04, minor: 0x00)
    /// JSON messages use `0x05XX` where XX is a rolling index (JsonPutRequest.java).
    public static let uiControl = WatchFileHandle(major: 0x05, minor: 0x00)
    public static let handActions = WatchFileHandle(major: 0x06, minor: 0x00)
    public static let assetBackgroundImages = WatchFileHandle(major: 0x07, minor: 0x00)
    public static let assetNotificationImages = WatchFileHandle(major: 0x07, minor: 0x01)
    public static let assetTranslations = WatchFileHandle(major: 0x07, minor: 0x02)
    public static let assetReplyImages = WatchFileHandle(major: 0x07, minor: 0x03)
    public static let configuration = WatchFileHandle(major: 0x08, minor: 0x00)
    public static let notificationPlay = WatchFileHandle(major: 0x09, minor: 0x00)
    public static let alarms = WatchFileHandle(major: 0x0A, minor: 0x00)
    public static let deviceInfo = WatchFileHandle(major: 0x0B, minor: 0x00)
    public static let notificationFilter = WatchFileHandle(major: 0x0C, minor: 0x00)
    public static let watchParameters = WatchFileHandle(major: 0x0E, minor: 0x00)
    public static let lookUpTable = WatchFileHandle(major: 0x0F, minor: 0x00)
    public static let rate = WatchFileHandle(major: 0x10, minor: 0x00)
    public static let replyMessages = WatchFileHandle(major: 0x13, minor: 0x00)
    public static let appCode = WatchFileHandle(major: 0x15, minor: 0xFE)

    static let names: [UInt16: String] = [
        0x0000: "OTA_FILE", 0x0100: "ACTIVITY_FILE", 0x0200: "HARDWARE_LOG_FILE", 0x0300: "FONT_FILE",
        0x0400: "MUSIC_INFO", 0x0500: "UI_CONTROL", 0x0600: "HAND_ACTIONS", 0x0700: "ASSET_BACKGROUND_IMAGES",
        0x0701: "ASSET_NOTIFICATION_IMAGES", 0x0702: "ASSET_TRANSLATIONS", 0x0703: "ASSET_REPLY_IMAGES",
        0x0800: "CONFIGURATION", 0x0900: "NOTIFICATION_PLAY", 0x0A00: "ALARMS", 0x0B00: "DEVICE_INFO",
        0x0C00: "NOTIFICATION_FILTER", 0x0E00: "WATCH_PARAMETERS", 0x0F00: "LOOK_UP_TABLE", 0x1000: "RATE",
        0x1300: "REPLY_MESSAGES", 0x15FE: "APP_CODE",
    ]

    public var description: String {
        let name = WatchFileHandle.names[rawValue] ?? (major == 0x05 ? "JSON" : "FILE")
        return String(format: "%@(0x%04X)", name, rawValue)
    }
}
