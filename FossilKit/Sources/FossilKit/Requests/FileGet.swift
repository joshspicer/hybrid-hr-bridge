import Foundation

/// Accumulates file data packets arriving on 3dda0004 (`[flags][data…]`, flags & 0x80 = last).
struct FileReceiveBuffer {
    var expectedSize: Int = 0
    var data = Data()
    var complete = false

    mutating func reset(size: Int) {
        expectedSize = size
        data = Data()
        data.reserveCapacity(size)
        complete = false
    }

    mutating func append(packet: Data) {
        guard !packet.isEmpty else { return }
        data.append(packet.dropFirst())
        if packet.byte(0) & 0x80 != 0 { complete = true }
    }
}

/// Reads a file by its (major, minor) handle without encryption.
/// Source: FileGetRawRequest.java
///   → 3dda0003 [01][minor][major][start u32 = 0][end u32 = 0xFFFFFFFF]
///   ← type 1: [x1][minor][major][status][size u32]
///   ← 3dda0004 data packets
///   ← type 8: [x8][handle u16][…][crc32 u32 @8]
public final class FileGetRequest: FossilRequest {
    public let major: UInt8
    public let minor: UInt8
    public let name: String
    public var timeout: TimeInterval = 60
    private var buffer = FileReceiveBuffer()

    public init(major: UInt8, minor: UInt8, name: String? = nil) {
        self.major = major
        self.minor = minor
        self.name = name ?? "FileGet \(WatchFileHandle(major: major, minor: minor))"
    }

    public convenience init(_ handle: WatchFileHandle, name: String? = nil) {
        self.init(major: handle.major, minor: handle.minor, name: name)
    }

    public func start(_ ctx: SessionContext) throws -> RequestStep<Data> {
        .pending([OutgoingWrite(.fileOperations, FileGetRequest.command(major: major, minor: minor))])
    }

    static func command(major: UInt8, minor: UInt8) -> Data {
        var w = ByteWriter(capacity: 11)
        w.u8(0x01)
        w.u8(minor)
        w.u8(major)
        w.u32(0)
        w.u32(0xFFFF_FFFF)
        return w.data
    }

    public func handle(_ n: WatchNotification, _ ctx: SessionContext) throws -> RequestStep<Data> {
        switch n.characteristic {
        case .fileOperations:
            let v = n.value
            switch responseType(v) {
            case 1:
                guard v.count >= 8 else { throw FossilError.unexpectedResponse("get-init \(v.hex)") }
                let status = v.byte(3)
                guard status == 0 else { throw FossilError.watchStatus(operation: name, code: status) }
                guard v.byte(1) == minor, v.byte(2) == major else { throw FossilError.unexpectedResponse("get-init handle \(v.hex)") }
                buffer.reset(size: Int(v.u32LE(at: 4)))
                return .wait
            case 8:
                guard v.count >= 12 else { throw FossilError.unexpectedResponse("get-done \(v.hex)") }
                let crc = CRC32.checksum(buffer.data)
                let expected = v.u32LE(at: 8)
                guard crc == expected else { throw FossilError.crcMismatch(expected: expected, actual: crc) }
                return .done(buffer.data, [])
            default:
                return .wait
            }
        case .fileData:
            buffer.append(packet: n.value)
            return .wait
        default:
            return .wait
        }
    }
}

/// Resolves the dynamic handle of a file type (e.g. ACTIVITY_FILE → 0x01XX).
/// Returns nil when the file is empty. Source: FileLookupRequest.java
///   → [02][FF][major]
///   ← type 2: [x2][handle u16][status][size u32]  (size 0 = empty)
///   ← 3dda0004 data: first two bytes are the resolved handle
///   ← type 8: [x8][…][crc32 u32 @8]
public final class FileLookupRequest: FossilRequest {
    public let major: UInt8
    public let name: String
    private var buffer = FileReceiveBuffer()

    public init(major: UInt8) {
        self.major = major
        self.name = "FileLookup 0x\(String(format: "%02X", major))"
    }

    public func start(_ ctx: SessionContext) throws -> RequestStep<WatchFileHandle?> {
        .pending([OutgoingWrite(.fileOperations, [0x02, 0xFF, major])])
    }

    public func handle(_ n: WatchNotification, _ ctx: SessionContext) throws -> RequestStep<WatchFileHandle?> {
        switch n.characteristic {
        case .fileOperations:
            let v = n.value
            switch responseType(v) {
            case 2:
                guard v.count >= 8 else { throw FossilError.unexpectedResponse("lookup \(v.hex)") }
                let status = v.byte(3)
                guard status == 0 else { throw FossilError.watchStatus(operation: name, code: status) }
                let size = Int(v.u32LE(at: 4))
                if size == 0 { return .done(nil, []) }
                buffer.reset(size: size)
                return .wait
            case 8:
                guard v.count >= 12 else { throw FossilError.unexpectedResponse("lookup-done \(v.hex)") }
                let crc = CRC32.checksum(buffer.data)
                let expected = v.u32LE(at: 8)
                guard crc == expected else { throw FossilError.crcMismatch(expected: expected, actual: crc) }
                guard buffer.data.count >= 2 else { throw FossilError.truncated("lookup result") }
                return .done(WatchFileHandle(buffer.data.u16LE(at: 0)), [])
            default:
                return .wait
            }
        case .fileData:
            buffer.append(packet: n.value)
            return .wait
        default:
            return .wait
        }
    }
}

/// Reads an encrypted file (activity, configuration). Must run directly after a successful
/// `VerifyPrivateKeyRequest`, whose random numbers seed the IV. Source: FileEncryptedGetRequest.java
///
/// Packet n (0-based) is AES-CTR encrypted with IV = base + summand·n (big-endian add on bytes 12…15).
/// The summand is not known up front: it is found on packet 1 by trying 0x1E…0x2F until the decrypted
/// header byte is 0x01 (or 0x81 for a final packet).
public final class FileEncryptedGetRequest: FossilRequest {
    public let handle: WatchFileHandle
    public let name: String
    public var timeout: TimeInterval = 120
    private var buffer = FileReceiveBuffer()
    private var baseIV = Data()
    private var packetCount = 0
    private var ivSummand = 0x1F
    /// Raw packets, kept so a wrong summand guess can be corrected once the CRC is known.
    private var encryptedPackets: [Data] = []

    public init(_ handle: WatchFileHandle) {
        self.handle = handle
        self.name = "FileEncryptedGet \(handle)"
    }

    public func start(_ ctx: SessionContext) throws -> RequestStep<Data> {
        .pending([OutgoingWrite(.fileOperations, FileGetRequest.command(major: handle.major, minor: handle.minor))])
    }

    public func handle(_ n: WatchNotification, _ ctx: SessionContext) throws -> RequestStep<Data> {
        switch n.characteristic {
        case .fileOperations:
            let v = n.value
            switch responseType(v) {
            case 1:
                guard v.count >= 8 else { throw FossilError.unexpectedResponse("get-init \(v.hex)") }
                let status = v.byte(3)
                guard status == 0 else { throw FossilError.watchStatus(operation: name, code: status) }
                guard v.byte(1) == handle.minor, v.byte(2) == handle.major else { throw FossilError.unexpectedResponse("get-init handle \(v.hex)") }
                baseIV = try EncryptedIV.base(ctx)
                buffer.reset(size: Int(v.u32LE(at: 4)))
                packetCount = 0
                encryptedPackets = []
                return .wait
            case 8:
                guard v.count >= 12 else { throw FossilError.unexpectedResponse("get-done \(v.hex)") }
                let expected = v.u32LE(at: 8)
                let crc = CRC32.checksum(buffer.data)
                if crc == expected { return .done(buffer.data, []) }
                // Gadgetbridge picks the first summand whose decrypted flag byte looks right, which is a
                // false positive ~1/256 of the time. Recover by trying every candidate against the CRC.
                if let key = ctx.secretKey {
                    for summand in 0x1E..<0x30 where summand != ivSummand {
                        if let data = try? decryptAll(key: key, summand: summand), CRC32.checksum(data) == expected {
                            FossilLog.warning("FileTransfer", "\(name): summand 0x\(String(format: "%02X", ivSummand)) was a false match; 0x\(String(format: "%02X", summand)) verified by CRC")
                            return .done(data, [])
                        }
                    }
                }
                throw FossilError.crcMismatch(expected: expected, actual: crc)
            default:
                return .wait
            }
        case .fileData:
            guard let key = ctx.secretKey, !baseIV.isEmpty else { throw FossilError.notAuthenticated }
            let encrypted = n.value
            encryptedPackets.append(encrypted)
            var result = Data()
            if packetCount == 1 {
                var found = false
                for summand in 0x1E..<0x30 {
                    let candidate = try AES.ctr(encrypted, key: key, iv: EncryptedIV.increment(baseIV, by: summand))
                    let currentLength = buffer.data.count + candidate.count - 1
                    let expected: UInt8 = currentLength == buffer.expectedSize ? 0x81 : 0x01
                    result = candidate
                    if candidate.first == expected {
                        ivSummand = summand
                        found = true
                        FossilLog.debug("FileTransfer", "\(name): IV summand 0x\(String(format: "%02X", summand))")
                        break
                    }
                }
                if !found { FossilLog.warning("FileTransfer", "\(name): no IV summand matched; decryption will likely fail") }
            } else {
                result = try AES.ctr(encrypted, key: key, iv: EncryptedIV.increment(baseIV, by: ivSummand * packetCount))
            }
            packetCount += 1
            buffer.append(packet: result)
            return .wait
        default:
            return .wait
        }
    }
}

extension FileEncryptedGetRequest {
    fileprivate func decryptAll(key: Data, summand: Int) throws -> Data {
        var out = FileReceiveBuffer()
        out.reset(size: buffer.expectedSize)
        for (n, packet) in encryptedPackets.enumerated() {
            out.append(packet: try AES.ctr(packet, key: key, iv: EncryptedIV.increment(baseIV, by: summand * n)))
        }
        return out.data
    }
}

/// Deletes a file. Source: FileDeleteRequest.java
///   → [0B][handle u16]   ← [8B][handle u16][status]
public final class FileDeleteRequest: FossilRequest {
    public let handle: WatchFileHandle
    public let name: String

    public init(_ handle: WatchFileHandle) {
        self.handle = handle
        self.name = "FileDelete \(handle)"
    }

    public func start(_ ctx: SessionContext) throws -> RequestStep<Void> {
        var w = ByteWriter(capacity: 3)
        w.u8(0x0B)
        w.u16(handle.rawValue)
        return .pending([OutgoingWrite(.fileOperations, w.data)])
    }

    public func handle(_ n: WatchNotification, _ ctx: SessionContext) throws -> RequestStep<Void> {
        guard n.characteristic == .fileOperations else { return .wait }
        let v = n.value
        guard v.count == 4, v.byte(0) == 0x8B else { throw FossilError.unexpectedResponse("delete \(v.hex)") }
        guard v.u16LE(at: 1) == handle.rawValue else { throw FossilError.unexpectedResponse("delete handle \(v.hex)") }
        let status = v.byte(3)
        guard status == 0 else { throw FossilError.watchStatus(operation: name, code: status) }
        return .done((), [])
    }
}
