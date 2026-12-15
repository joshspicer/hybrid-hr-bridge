import Foundation

/// Contents of the DEVICE_INFO file (0x0B00). Source: GetDeviceInfoRequest.java,
/// SupportedFileVersionsInfo.java, DeviceSecurityVersionInfo.java
public struct DeviceInfoFile: Sendable {
    /// major handle → supported file format version
    public var supportedFileVersions: [UInt8: UInt16] = [:]
    public var securityVersion: String?
    public var rawItems: [UInt16: Data] = [:]

    public init(payload: Data) throws {
        var r = ByteReader(payload)
        while r.remaining >= 3 {
            let type = try r.u16()
            let length = Int(try r.u8())
            let item = try r.bytes(length)
            rawItems[type] = item
            switch type {
            case 0x0A:
                var ir = ByteReader(item)
                while ir.remaining >= 3 {
                    let handle = try ir.u8()
                    supportedFileVersions[handle] = try ir.u16()
                }
            case 0x0E where item.count >= 2:
                securityVersion = "\(item.byte(0)).\(item.byte(1))"
            default:
                break
            }
        }
        // SupportedFileVersionsInfo.parsePayload adds these unconditionally.
        supportedFileVersions[0x13] = 0x0002
        supportedFileVersions[0x15] = 0x0003
    }
}

/// Firmware string from the Device Information Service, e.g. "DN1.0.2.20r.v5".
/// Gadgetbridge extracts "2.20" with `(?<=[A-Z]{2}[0-9]\.[0-9]\.)[0-9]+\.[0-9]+` (QHybridSupport).
public struct FirmwareVersion: Comparable, CustomStringConvertible, Sendable {
    public let raw: String
    public let major: Int
    public let minor: Int

    public init(_ raw: String) {
        self.raw = raw
        let pattern = try! NSRegularExpression(pattern: "(?<=[A-Z]{2}[0-9]\\.[0-9]\\.)([0-9]+)\\.([0-9]+)")
        if let m = pattern.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           let a = Range(m.range(at: 1), in: raw), let b = Range(m.range(at: 2), in: raw) {
            major = Int(raw[a]) ?? 0
            minor = Int(raw[b]) ?? 0
        } else {
            major = 0
            minor = 0
        }
    }

    public init(major: Int, minor: Int) {
        self.raw = "\(major).\(minor)"
        self.major = major
        self.minor = minor
    }

    public var isKnown: Bool { major > 0 || minor > 0 }
    public var short: String { "\(major).\(minor)" }
    public var description: String { raw }

    public static func < (a: Self, b: Self) -> Bool { (a.major, a.minor) < (b.major, b.minor) }

    /// Dummy firmware Gadgetbridge refuses to initialise.
    public var isDummy: Bool { raw.contains("prod") }
}

/// Model numbers. Source: adapter/WatchAdapter.getModelName
public enum WatchModel {
    public static func name(for model: String) -> String {
        switch model {
        case "HW.0.0": return "Q Commuter"
        case "HL.0.0": return "Q Activist"
        case "IV.0.0": return "Hybrid HR"
        case "DN.1.0": return "Hybrid HR Collider"
        case "WA.0.0", "VA.0.0": return "Fossil Gen. 6 Hybrid"
        default: return model.isEmpty ? "Hybrid HR" : "Hybrid HR (\(model))"
        }
    }
}
