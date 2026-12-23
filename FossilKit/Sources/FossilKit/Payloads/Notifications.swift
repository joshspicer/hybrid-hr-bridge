import Foundation

/// Source: requests/fossil/notification/NotificationType.java
public enum NotificationType: UInt8, Sendable {
    case incomingCall = 1
    case text = 2
    case notification = 3
    case email = 4
    case calendar = 5
    case missedCall = 6
    case dismissNotification = 7
}

/// The NOTIFICATION_PLAY file (0x0900). Source: PlayNotificationRequest.createFile
///
///   [total u16][10][type][flags][4][4][titleLen][senderLen][messageLen][messageId u32][packageCRC u32]
///   [title\0][sender\0][message\0]
///
/// The watch matches `packageCRC` against the NOTIFICATION_FILTER entries to pick the icon; entries
/// are keyed by CRC32 of the "package name" (on iOS we use bundle identifiers).
public enum NotificationPayload {
    /// CRC used by Gadgetbridge for calls (bytes 80 00 59 B7, little-endian) — PlayCallNotificationRequest.
    /// It is `packageCRC("com.apple.mobilephone")`: the iPhone's Phone app in Fossil's key format.
    public static let callPackageCRC: UInt32 = 0xB759_0080

    /// The watch's key for an app: CRC32 of the bundle ID *including its trailing NUL* (Fossil BLE SDK
    /// `NotificationFilter(String)` and `AppNotification`, Skagen Smartwatches 5.1.20). Gadgetbridge leaves
    /// the NUL out, which works for notifications it plays itself (filter and notification agree) but
    /// can't match a key the watch computes. "generic" and "" are Gadgetbridge's own names: kept as is.
    public static func packageCRC(_ packageName: String) -> UInt32 {
        if packageName.isEmpty || packageName == "generic" { return CRC32.checksum(packageName) }
        return CRC32.checksum(Array(packageName.utf8) + [0])
    }

    public static func build(type: NotificationType, flags: UInt8, title: String, sender: String,
                             message: String, packageCRC: UInt32, messageId: UInt32) -> Data {
        let titleBytes = Array(title.utf8) + [0]
        let senderBytes = Array(sender.utf8) + [0]
        // Gadgetbridge truncates to 475 *characters*; we truncate on a UTF-8 boundary to stay < 255 bytes,
        // since the length field is a single byte.
        let messageBytes = truncatedUTF8(message, maxBytes: 250) + [0]
        let clippedTitle = Array(titleBytes.prefix(255))
        let clippedSender = Array(senderBytes.prefix(255))
        let total = 10 + 4 + 4 + clippedTitle.count + clippedSender.count + messageBytes.count
        var w = ByteWriter(capacity: total)
        w.u16(UInt16(total))
        w.u8(10)
        w.u8(type.rawValue)
        w.u8(flags)
        w.u8(4)
        w.u8(4)
        w.u8(UInt8(clippedTitle.count))
        w.u8(UInt8(clippedSender.count))
        w.u8(UInt8(messageBytes.count))
        w.u32(messageId)
        w.u32(packageCRC)
        w.bytes(clippedTitle)
        w.bytes(clippedSender)
        w.bytes(messageBytes)
        return w.data
    }

    /// PlayTextNotificationRequest: type NOTIFICATION, flags 0x02. GB passes the package name as title.
    public static func text(packageName: String, sender: String, message: String, messageId: UInt32) -> Data {
        build(type: .notification, flags: 0x02, title: packageName, sender: sender, message: message,
              packageCRC: packageCRC(packageName), messageId: messageId)
    }

    /// PlayCallNotificationRequest.
    public static func call(caller: String, start: Bool, quickReplies: Bool) -> Data {
        let flags: UInt8 = start ? (quickReplies ? 0b0011_1000 : 0b0001_1000) : 0b0000_0010
        return build(type: start ? .incomingCall : .dismissNotification, flags: flags, title: "whatever",
                     sender: caller, message: "Incoming Call", packageCRC: callPackageCRC, messageId: 1)
    }

    /// DismissTextNotificationRequest.
    public static func dismiss(messageId: UInt32) -> Data {
        build(type: .dismissNotification, flags: 2, title: "", sender: "", message: "",
              packageCRC: packageCRC(""), messageId: messageId)
    }

    static func truncatedUTF8(_ s: String, maxBytes: Int) -> [UInt8] {
        var out: [UInt8] = []
        for scalar in s.unicodeScalars {
            let enc = Array(String(scalar).utf8)
            if out.count + enc.count > maxBytes { break }
            out += enc
        }
        return out
    }
}

/// One NOTIFICATION_FILTER entry. Source: devices/qhybrid/NotificationHRConfiguration.java
public struct NotificationFilter: Equatable, Sendable {
    public var packageName: String
    public var iconName: String
    public var packageCRC: UInt32
    /// Fields Fossil's own app always sets and Gadgetbridge never sends (Fossil BLE SDK
    /// `NotificationFilterFileFormat`, Skagen Smartwatches 5.1.20): 0xC4 display config
    /// (`DisplayConfigType`: 0 NO_DISPLAYED, 1 DISPLAYED) and 0xC3 vibration pattern
    /// (`NotificationVibePattern`: 0 auto, 1 call, 2 text, 3 email, 4 other apps, 5–8 short/long, 9 none).
    public var displayed: Bool?
    public var vibePattern: UInt8?

    public init(packageName: String, iconName: String, packageCRC: UInt32? = nil,
                displayed: Bool? = nil, vibePattern: UInt8? = nil) {
        self.packageName = packageName
        self.iconName = iconName
        self.packageCRC = packageCRC ?? NotificationPayload.packageCRC(packageName)
        self.displayed = displayed
        self.vibePattern = vibePattern
    }

    public static let generic = NotificationFilter(packageName: "generic", iconName: "general_white.bin")
    public static let call = NotificationFilter(packageName: "call", iconName: "icIncomingCall.icon", packageCRC: NotificationPayload.callPackageCRC,
                                                displayed: true, vibePattern: 1)

    /// An app's entry as Fossil's app writes it: displayed, with a vibration pattern.
    public static func app(_ bundleID: String) -> NotificationFilter {
        let isMessages = bundleID == "com.apple.MobileSMS"
        return NotificationFilter(packageName: bundleID, iconName: isMessages ? DefaultIcons.messageName : DefaultIcons.genericName,
                                  displayed: true, vibePattern: isMessages ? 2 : bundleID == "com.apple.mobilemail" ? 3 : 4)
    }

    /// The whole list for the chosen apps. Phone is already there: `call` has its key.
    public static func list(apps: [String]) -> [NotificationFilter] {
        [.generic, .call] + apps.map(app).filter { $0.packageCRC != NotificationPayload.callPackageCRC }
    }

    /// Source: NotificationFilterPutHRRequest.createFile
    public static func encode(_ filters: [NotificationFilter]) -> Data {
        var out = ByteWriter()
        for f in filters {
            let isCall = f.packageName == "call"
            var w = ByteWriter()
            // Field order as Fossil writes it: 04, 80, (02), C1, (C2), C4, C3, 82.
            w.u8(0x04); w.u8(4); w.u32(f.packageCRC)          // PACKAGE_NAME_CRC
            w.u8(0x80); w.u8(1); w.u8(0)                     // GROUP_ID
            w.u8(0xC1); w.u8(1); w.u8(0xFF)                  // PRIORITY
            if let d = f.displayed { w.u8(0xC4); w.u8(1); w.u8(d ? 1 : 0) } // DISPLAY_CONFIG
            if let v = f.vibePattern { w.u8(0xC3); w.u8(1); w.u8(v) }      // VIBE_PATTERN
            if isCall {
                let incoming = "icIncomingCall.icon", missed = "icMissedCall.icon"
                w.u8(0x82); w.u8(UInt8(incoming.utf8.count + 4))
                w.u8(0x02); w.u8(0x00); w.u8(UInt8(incoming.utf8.count + 1)); w.cString(incoming)
                w.u8(0x40); w.u8(0x00); w.u8(UInt8(missed.utf8.count + 1)); w.cString(missed)
                w.u8(0xBD); w.u8(0x00); w.u8(UInt8(incoming.utf8.count + 1)); w.cString(incoming)
            } else if !f.iconName.isEmpty {
                w.u8(0x82); w.u8(UInt8(f.iconName.utf8.count + 4))
                w.u8(0xFF); w.u8(0x00); w.u8(UInt8(f.iconName.utf8.count + 1)); w.cString(f.iconName)
            }
            out.u16(UInt16(w.data.count)) // entry length: 12 + icon (name + 6), +44 for call's three icons
            out.bytes(w.data)
        }
        return out.data
    }
}

/// A 2-bit-grey + 2-bit-alpha RLE icon in the notification image asset file.
/// Source: NotificationImage.java / NotificationImagePutRequest.prepareFileData
public struct NotificationIcon: Equatable, Sendable {
    public var fileName: String
    public var width: Int
    public var height: Int
    /// RLE-encoded pixels (without the 0xFF 0xFF terminator).
    public var rleData: Data

    public init(fileName: String, width: Int, height: Int, rleData: Data) {
        self.fileName = fileName; self.width = width; self.height = height; self.rleData = rleData
    }

    /// Creates an icon from 8-bit luminance + alpha pixels (row-major, width × height ≤ 24 × 24).
    public init(fileName: String, image: GrayImage) {
        self.fileName = fileName
        self.width = image.width
        self.height = image.height
        self.rleData = RLE.encode(image.notificationPixels())
    }

    public static func encode(_ icons: [NotificationIcon]) -> Data {
        var w = ByteWriter()
        for icon in icons {
            let size = icon.fileName.utf8.count + 3 + icon.rleData.count + 2
            w.u16(UInt16(size))
            w.cString(icon.fileName)
            w.u8(UInt8(icon.width))
            w.u8(UInt8(icon.height))
            w.bytes(icon.rleData)
            w.u8(0xFF); w.u8(0xFF)
        }
        return w.data
    }
}

/// QuickReplyConfigurationPutRequest.createFile (REPLY_MESSAGES, 0x1300).
public enum QuickReplies {
    public static func encode(_ replies: [String]) -> Data {
        let header: [UInt8] = [0x02, 0x0B, 0x46, 0x00, 0x03, 0x19, 0x00, 0x00, 0x00]
        let icon = Array("icMessage.icon".utf8) + [0]
        let processed = replies.prefix(16).map { Array(String($0.prefix(50)).utf8) + [0] }
        let fileLength = processed.reduce(0) { $0 + 8 + $1.count + icon.count }
        var w = ByteWriter()
        w.bytes(header)
        w.u32(UInt32(fileLength))
        for (i, msg) in processed.enumerated() {
            w.u16(UInt16(8 + msg.count + icon.count))
            w.u8(0x08)
            w.u8(UInt8(i))
            w.u16(UInt16(msg.count))
            w.u16(UInt16(icon.count))
            w.bytes(msg)
            w.bytes(icon)
        }
        return w.data
    }
}

/// MusicInfoSetRequest.createFile (MUSIC_INFO, 0x0400).
public enum MusicInfo {
    public static func encode(artist: String, album: String, title: String) -> Data {
        // One-byte length fields: keep each string well below 255 bytes.
        let t = NotificationPayload.truncatedUTF8(title, maxBytes: 80) + [0]
        let ar = NotificationPayload.truncatedUTF8(artist, maxBytes: 80) + [0]
        let al = NotificationPayload.truncatedUTF8(album, maxBytes: 80) + [0]
        let length = t.count + ar.count + al.count + 8
        var w = ByteWriter(capacity: length)
        w.u16(UInt16(length))
        w.u8(0x01)
        w.u8(UInt8(t.count))
        w.u8(UInt8(ar.count))
        w.u8(UInt8(al.count))
        w.u8(0x0C)
        w.u8(0x00)
        w.bytes(t); w.bytes(ar); w.bytes(al)
        return w.data
    }
}

/// Phone → watch music state (MusicControlRequest.MUSIC_PHONE_REQUEST), written to 3dda0006 as [02 05 cmd 00].
public enum MusicPhoneCommand: UInt8, Sendable {
    case setPlaying = 0x00, setPaused = 0x01, playPause = 0x02, next = 0x03, previous = 0x04, volumeUp = 0x05, volumeDown = 0x06
}

/// Watch → phone music requests (MusicControlRequest.MUSIC_WATCH_REQUEST).
public enum MusicWatchCommand: UInt8, Sendable {
    case playPause = 0x02, next = 0x03, previous = 0x04, volumeUp = 0x05, volumeDown = 0x06
}
