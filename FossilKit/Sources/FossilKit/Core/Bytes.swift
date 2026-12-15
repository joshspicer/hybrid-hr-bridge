import Foundation

/// Little-endian byte writer. Every multi-byte integer in the Fossil protocol is little-endian
/// (Gadgetbridge always calls `ByteBuffer.order(ByteOrder.LITTLE_ENDIAN)`).
public struct ByteWriter {
    public private(set) var data: Data

    public init(capacity: Int = 64) {
        data = Data()
        data.reserveCapacity(capacity)
    }

    public var count: Int { data.count }

    public mutating func u8(_ v: UInt8) { data.append(v) }
    public mutating func i8(_ v: Int8) { data.append(UInt8(bitPattern: v)) }
    public mutating func u16(_ v: UInt16) { data.append(UInt8(v & 0xFF)); data.append(UInt8(v >> 8)) }
    public mutating func i16(_ v: Int16) { u16(UInt16(bitPattern: v)) }
    public mutating func u32(_ v: UInt32) {
        for shift in stride(from: 0, through: 24, by: 8) { data.append(UInt8((v >> UInt32(shift)) & 0xFF)) }
    }
    public mutating func i32(_ v: Int32) { u32(UInt32(bitPattern: v)) }
    public mutating func bytes(_ b: [UInt8]) { data.append(contentsOf: b) }
    public mutating func bytes(_ d: Data) { data.append(d) }
    /// UTF-8 string followed by a NUL terminator.
    public mutating func cString(_ s: String) { data.append(contentsOf: Array(s.utf8)); data.append(0) }
}

/// Little-endian byte reader with bounds checking.
public struct ByteReader {
    public let data: Data
    public var position: Int

    public init(_ data: Data, position: Int = 0) {
        self.data = Data(data) // re-base indices to 0
        self.position = position
    }

    public var remaining: Int { data.count - position }
    public var isAtEnd: Bool { remaining <= 0 }

    public mutating func u8() throws -> UInt8 {
        guard remaining >= 1 else { throw FossilError.truncated("u8 at \(position)") }
        defer { position += 1 }
        return data[position]
    }
    public mutating func i8() throws -> Int8 { Int8(bitPattern: try u8()) }
    public mutating func u16() throws -> UInt16 {
        guard remaining >= 2 else { throw FossilError.truncated("u16 at \(position)") }
        defer { position += 2 }
        return UInt16(data[position]) | (UInt16(data[position + 1]) << 8)
    }
    public mutating func i16() throws -> Int16 { Int16(bitPattern: try u16()) }
    public mutating func u32() throws -> UInt32 {
        guard remaining >= 4 else { throw FossilError.truncated("u32 at \(position)") }
        defer { position += 4 }
        var v: UInt32 = 0
        for i in 0..<4 { v |= UInt32(data[position + i]) << UInt32(8 * i) }
        return v
    }
    public mutating func i32() throws -> Int32 { Int32(bitPattern: try u32()) }
    public mutating func bytes(_ n: Int) throws -> Data {
        guard n >= 0, remaining >= n else { throw FossilError.truncated("\(n) bytes at \(position)") }
        defer { position += n }
        return data.subdata(in: position..<(position + n))
    }
    public mutating func skip(_ n: Int) throws { _ = try bytes(n) }
    /// Reads a string of `n` bytes, trimming a trailing NUL if present.
    public mutating func string(_ n: Int) throws -> String {
        var b = try bytes(n)
        if let last = b.last, last == 0 { b.removeLast() }
        return String(decoding: b, as: UTF8.self)
    }
}

public extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }

    /// Parses a hex string, tolerating whitespace, colons and a leading 0x.
    init?(hexString: String) {
        var s = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("0x") { s = String(s.dropFirst(2)) }
        s = s.filter { !$0.isWhitespace && $0 != ":" && $0 != "-" }
        guard s.count % 2 == 0 else { return nil }
        var out = Data(capacity: s.count / 2)
        var idx = s.startIndex
        while idx < s.endIndex {
            let next = s.index(idx, offsetBy: 2)
            guard let b = UInt8(s[idx..<next], radix: 16) else { return nil }
            out.append(b)
            idx = next
        }
        self = out
    }

    func u16LE(at offset: Int) -> UInt16 {
        let base = startIndex + offset
        return UInt16(self[base]) | (UInt16(self[base + 1]) << 8)
    }

    func u32LE(at offset: Int) -> UInt32 {
        let base = startIndex + offset
        var v: UInt32 = 0
        for i in 0..<4 { v |= UInt32(self[base + i]) << UInt32(8 * i) }
        return v
    }

    /// Byte at a zero-based offset regardless of the Data's startIndex.
    func byte(_ offset: Int) -> UInt8 { self[startIndex + offset] }
}
