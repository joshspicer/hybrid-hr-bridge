import Foundation

/// The `.wapp` container for Hybrid HR apps and watchfaces.
/// Sources: devices/qhybrid/FossilAppWriter.java, FossilFileReader.java, Fossil-HR-SDK tools/pack.py & unpack.py
///
/// ```
/// 0x00  FE 15            file handle (APP_CODE)
/// 0x02  03 00            file version
/// 0x04  u32 0            offset
/// 0x08  u32 size         length of the body below
/// 0x0C  body:
///       u8  type         1 = watchface, 2 = app (first octet of app.json "version")
///       u8  major, u8 minor, u8 0
///       u32 0, u32 0
///       u32 offsets: code, icons, layout, display_name, display_name (again), config, end
///       u32 × 9 zero
///       0x58 sections, each a sequence of [nameLen u8 incl. NUL][name\0][size u16][contents]
///            layout / display_name / config contents carry a trailing NUL counted in size
/// end   u32 CRC32C(body)
/// ```
/// Offsets are absolute (from byte 0 of the whole file), hence the first section starts at 88.
public struct WappFile: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var name: String
        public var data: Data
        public init(name: String, data: Data) { self.name = name; self.data = data }
    }

    public enum Kind: UInt8, Sendable { case watchface = 1, app = 2 }

    public var kindByte: UInt8
    public var versionMajor: UInt8
    public var versionMinor: UInt8
    /// Fourth octet of app.json "version" (always 0 in the wild).
    public var versionExtra: UInt8 = 0
    public var code: [Entry]
    public var icons: [Entry]
    public var layout: [Entry]
    public var displayName: [Entry]
    public var config: [Entry]

    public init(kind: Kind = .app, versionMajor: UInt8, versionMinor: UInt8, code: [Entry], icons: [Entry] = [],
                layout: [Entry] = [], displayName: [Entry] = [], config: [Entry] = []) {
        self.kindByte = kind.rawValue
        self.versionMajor = versionMajor
        self.versionMinor = versionMinor
        self.code = code
        self.icons = icons
        self.layout = layout
        self.displayName = displayName
        self.config = config
    }

    /// App identifier = name of the first code file (FossilFileReader.parseApp).
    public var identifier: String { code.first?.name ?? "" }
    public var version: String { "\(versionMajor).\(versionMinor)" }
    public var kind: Kind? { Kind(rawValue: kindByte) }
    /// FossilFileReader: a watchface carries a display_name file called "theme_class".
    public var isWatchface: Bool { displayName.contains { $0.name == "theme_class" } }
    public var displayTitle: String {
        if let d = displayName.first(where: { $0.name == "display_name" }) {
            return String(decoding: d.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        }
        return identifier
    }

    /// The same app under another identifier (the code entry's name, which the watch uses as the app
    /// name) and title, so one app can be installed several times, e.g. once per button. The JS reads
    /// its own `node_name` at run time, so each copy knows which one it is.
    public func renamed(to identifier: String, title: String? = nil) -> WappFile {
        var copy = self
        if !copy.code.isEmpty { copy.code[0].name = identifier }
        if let title, let i = copy.displayName.firstIndex(where: { $0.name == "display_name" }) {
            copy.displayName[i].data = Data(title.utf8)
        }
        return copy
    }

    // MARK: - Encoding

    public func encoded() -> Data {
        let codeData = Self.section(code, appendNull: false)
        let iconData = Self.section(icons, appendNull: false)
        let layoutData = Self.section(layout, appendNull: true)
        let nameData = Self.section(displayName, appendNull: true)
        let configData = Self.section(config, appendNull: true)

        let offCode = 88
        let offIcons = offCode + codeData.count
        let offLayout = offIcons + iconData.count
        let offName = offLayout + layoutData.count
        let offConfig = offName + nameData.count
        let offEnd = offConfig + configData.count

        var body = ByteWriter(capacity: offEnd)
        body.u8(kindByte)
        body.u8(versionMajor)
        body.u8(versionMinor)
        body.u8(versionExtra)
        body.u32(0)
        body.u32(0)
        for o in [offCode, offIcons, offLayout, offName, offName, offConfig, offEnd] { body.u32(UInt32(o)) }
        for _ in 0..<9 { body.u32(0) }
        body.bytes(codeData)
        body.bytes(iconData)
        body.bytes(layoutData)
        body.bytes(nameData)
        body.bytes(configData)

        var file = ByteWriter(capacity: body.count + 16)
        file.u16(WatchFileHandle.appCode.rawValue)
        file.u16(0x0003)
        file.u32(0)
        file.u32(UInt32(body.count))
        file.bytes(body.data)
        file.u32(CRC32C.checksum(body.data))
        return file.data
    }

    private static func section(_ entries: [Entry], appendNull: Bool) -> Data {
        var w = ByteWriter()
        for e in entries {
            let name = Array(e.name.utf8)
            w.u8(UInt8(name.count + 1))
            w.bytes(name)
            w.u8(0)
            w.u16(UInt16(e.data.count + (appendNull ? 1 : 0)))
            w.bytes(e.data)
            if appendNull { w.u8(0) }
        }
        return w.data
    }

    // MARK: - Decoding

    public init(data: Data) throws {
        let d = Data(data)
        guard d.count >= 88 + 4 else { throw FossilError.invalidFile("too short for a .wapp (\(d.count) bytes)") }
        guard d.u16LE(at: 0) == WatchFileHandle.appCode.rawValue else {
            throw FossilError.invalidFile(String(format: "not an app file (handle 0x%04X)", d.u16LE(at: 0)))
        }
        let size = Int(d.u32LE(at: 8))
        guard 12 + size + 4 <= d.count else { throw FossilError.invalidFile("declared size \(size) exceeds file") }
        let body = d.subdata(in: 12..<(12 + size))
        let crc = d.u32LE(at: 12 + size)
        let actual = CRC32C.checksum(body)
        guard crc == actual else { throw FossilError.crcMismatch(expected: crc, actual: actual) }

        kindByte = d.byte(12)
        versionMajor = d.byte(13)
        versionMinor = d.byte(14)
        versionExtra = d.byte(15)
        var r = ByteReader(d, position: 24)
        let offCode = Int(try r.u32()), offIcons = Int(try r.u32()), offLayout = Int(try r.u32())
        let offName = Int(try r.u32()); _ = try r.u32()
        let offConfig = Int(try r.u32()), offEnd = Int(try r.u32())
        guard offCode <= offIcons, offIcons <= offLayout, offLayout <= offName, offName <= offConfig,
              offConfig <= offEnd, offEnd <= 12 + size else { throw FossilError.invalidFile("inconsistent section offsets") }
        code = try Self.parse(d, offCode, offIcons, cutNull: false)
        icons = try Self.parse(d, offIcons, offLayout, cutNull: false)
        layout = try Self.parse(d, offLayout, offName, cutNull: true)
        displayName = try Self.parse(d, offName, offConfig, cutNull: true)
        config = try Self.parse(d, offConfig, offEnd, cutNull: true)
    }

    private static func parse(_ d: Data, _ start: Int, _ end: Int, cutNull: Bool) throws -> [Entry] {
        var r = ByteReader(d, position: start)
        var out: [Entry] = []
        while r.position < end {
            let nameLen = Int(try r.u8())
            let name = try r.string(nameLen)
            var size = Int(try r.u16())
            if cutNull { size -= 1 }
            let contents = try r.bytes(max(0, size))
            if cutNull { _ = try r.u8() }
            out.append(Entry(name: name, data: contents))
        }
        return out
    }

    /// Decoded icon images (for previews).
    public func iconImage(named name: String) -> GrayImage? {
        guard let e = icons.first(where: { $0.name == name }) else { return nil }
        return GrayImage.decodeRLE(e.data)
    }

    public func configJSON(named name: String) -> Any? {
        guard let e = config.first(where: { $0.name == name }) else { return nil }
        return try? JSONSerialization.jsonObject(with: e.data)
    }
}
