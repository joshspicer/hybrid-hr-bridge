import Foundation

/// The 12-byte header + payload + CRC32C trailer every "file" on the watch carries.
/// Source: FilePutRequest.createFilePayload (plain) / FileEncryptedPutRequest.prepareFilePackets (encrypted).
public enum FileContainer {
    public static func wrap(_ payload: Data, handle: WatchFileHandle, version: UInt16) -> Data {
        var w = ByteWriter(capacity: payload.count + 16)
        w.u16(handle.rawValue)
        w.u16(version)
        if handle == .replyMessages {
            w.bytes([0x00, 0x00, 0x0D, 0x00])
        } else {
            w.u32(0) // offset
        }
        w.u32(UInt32(payload.count))
        w.bytes(payload)
        w.u32(CRC32C.checksum(payload))
        return w.data
    }

    /// Strips header & trailer (FileGetRequest.handleFileRawData), validating the CRC32C when present.
    public static func unwrap(_ file: Data) throws -> Data {
        guard file.count >= 16 else { throw FossilError.truncated("file container (\(file.count) bytes)") }
        let payload = file.subdata(in: (file.startIndex + 12)..<(file.endIndex - 4))
        return payload
    }
}

/// Uploads a file. Covers both FilePutRawRequest (plain) and FileEncryptedPutRequest (encrypted).
///
/// Protocol (3dda0003 unless noted):
///   → [03][handle u16][offset u32 = 0][size u32][size u32]
///   ← type 3, length 5: watch is ready → phone streams packets on 3dda0004: [index u8][chunk…]
///   ← type 8 (length > 4): [08][handle u16][status][…][crc32 u32 @8] — CRC32 of everything sent
///   → [04][handle u16] (close)
///   ← type 4, length 4: [84][handle u16][status] → done
///   ← type 9: upload timed out on the watch
public final class FilePutRequest: FossilRequest {
    public enum Mode {
        /// `data` already contains the 12-byte header and CRC32C trailer (e.g. a .wapp file, JSON puts).
        case raw
        /// `data` is the bare payload; wrap it with the handle's supported file version (FilePutRequest).
        case wrapped
        /// Bare payload; wrap with version 0x0002 and AES-CTR encrypt the packets (FileEncryptedPutRequest).
        case encrypted
    }

    public let handle: WatchFileHandle
    public let name: String
    public var timeout: TimeInterval
    private let payload: Data
    private let mode: Mode
    private var fileBytes = Data()
    private var fullCRC: UInt32 = 0
    private var closing = false
    /// Reports (bytesQueued, totalBytes) as packets are generated.
    public var onProgress: ((Int, Int) -> Void)?
    private var sentBytes = 0

    /// Progress per data packet as it is actually written (each packet carries 1 index byte).
    public func wrote(_ write: OutgoingWrite) {
        guard write.characteristic == .fileData, !fileBytes.isEmpty else { return }
        sentBytes = min(fileBytes.count, sentBytes + max(0, write.data.count - 1))
        onProgress?(sentBytes, fileBytes.count)
    }

    public init(handle: WatchFileHandle, data: Data, mode: Mode, name: String? = nil) {
        self.handle = handle
        self.payload = data
        self.mode = mode
        self.name = name ?? "FilePut \(handle)"
        // Large app uploads can take a while over a slow link.
        self.timeout = max(30, Double(data.count) / 2_000)
    }

    public func start(_ ctx: SessionContext) throws -> RequestStep<Void> {
        switch mode {
        case .raw: fileBytes = payload
        case .wrapped: fileBytes = FileContainer.wrap(payload, handle: handle, version: ctx.fileVersion(for: handle))
        case .encrypted:
            // FileEncryptedPutRequest hard-codes the version bytes {2, 0}.
            fileBytes = FileContainer.wrap(payload, handle: handle, version: 0x0002)
            guard ctx.secretKey != nil, ctx.phoneRandom != nil, ctx.watchRandom != nil else { throw FossilError.notAuthenticated }
        }
        fullCRC = CRC32.checksum(fileBytes)
        var w = ByteWriter(capacity: 15)
        w.u8(0x03)
        w.u16(handle.rawValue)
        w.u32(0)
        w.u32(UInt32(fileBytes.count))
        w.u32(UInt32(fileBytes.count))
        FossilLog.debug("FileTransfer", "\(name): \(fileBytes.count) bytes, crc32=\(String(format: "%08x", fullCRC))")
        return .pending([OutgoingWrite(.fileOperations, w.data)])
    }

    public func handle(_ n: WatchNotification, _ ctx: SessionContext) throws -> RequestStep<Void> {
        guard n.characteristic == .fileOperations else { return .wait }
        let v = n.value
        switch responseType(v) {
        case 3:
            guard v.count == 5 else { throw FossilError.unexpectedResponse("put-init length \(v.count): \(v.hex)") }
            // Gadgetbridge doesn't check this byte, but on hardware SOCKET_ALREADY_OPEN here (a failed upload
            // left open) led to MISS_PACKET after the whole file was sent, so stop before streaming.
            guard v.byte(3) == 0 else { throw FossilError.watchStatus(operation: name, code: v.byte(3)) }
            return .pending(try makePackets(ctx))
        case 8:
            if v.count == 4 { return .wait }
            guard v.count >= 12 else { throw FossilError.unexpectedResponse("put-ack \(v.hex)") }
            let status = v.byte(3)
            guard status == 0 else { throw FossilError.watchStatus(operation: name, code: status) }
            guard v.u16LE(at: 1) == handle.rawValue else { throw FossilError.unexpectedResponse("put-ack handle \(v.hex)") }
            let crc = v.u32LE(at: 8)
            guard crc == fullCRC else { throw FossilError.crcMismatch(expected: fullCRC, actual: crc) }
            closing = true
            var w = ByteWriter(capacity: 3)
            w.u8(0x04)
            w.u16(handle.rawValue)
            return .pending([OutgoingWrite(.fileOperations, w.data)])
        case 4:
            if v.count == 9 { return .wait }
            guard v.count == 4 else { throw FossilError.unexpectedResponse("close \(v.hex)") }
            guard v.u16LE(at: 1) == handle.rawValue else { throw FossilError.unexpectedResponse("close handle \(v.hex)") }
            let status = v.byte(3)
            guard status == 0 else { throw FossilError.watchStatus(operation: name, code: status) }
            return .done((), [])
        case 9:
            throw FossilError.timeout("\(name): watch reported a file put timeout")
        default:
            FossilLog.debug("FileTransfer", "\(name): ignoring \(v.hex)")
            return .wait
        }
    }

    private func makePackets(_ ctx: SessionContext) throws -> [OutgoingWrite] {
        let maxPacket = max(1, ctx.maximumWriteLength - 1)
        var writes: [OutgoingWrite] = []
        var index = 0
        var offset = 0
        var iv: Data?
        if mode == .encrypted { iv = try EncryptedIV.base(ctx) }
        while offset < fileBytes.count {
            let len = min(maxPacket, fileBytes.count - offset)
            var packet = Data(capacity: len + 1)
            packet.append(UInt8(truncatingIfNeeded: index))
            packet.append(fileBytes.subdata(in: offset..<(offset + len)))
            if let iv, let key = ctx.secretKey {
                // GB calls cipher.doFinal(packet) per packet, which resets the cipher to its initial IV:
                // every packet is encrypted with the keystream starting at the same IV.
                packet = try AES.ctr(packet, key: key, iv: iv)
            }
            writes.append(OutgoingWrite(.fileData, packet))
            offset += len
            index += 1
        }
        sentBytes = 0
        FossilLog.debug("FileTransfer", "\(name): streaming \(writes.count) packets of ≤\(maxPacket) bytes")
        return writes
    }
}

/// IV construction shared by encrypted get / put (FileEncryptedGetRequest.initDecryption).
public enum EncryptedIV {
    static func base(_ ctx: SessionContext) throws -> Data {
        guard let phone = ctx.phoneRandom, let watch = ctx.watchRandom else { throw FossilError.notAuthenticated }
        return try base(phoneRandom: phone, watchRandom: watch)
    }

    /// iv[2..<8] = phone[0..<6], iv[9..<16] = watch[0..<7], then iv[7] += 1.
    public static func base(phoneRandom phone: Data, watchRandom watch: Data) throws -> Data {
        guard phone.count >= 6, watch.count >= 7 else { throw FossilError.notAuthenticated }
        var iv = Data(count: 16)
        iv.replaceSubrange(2..<8, with: Data(phone).prefix(6))
        iv.replaceSubrange(9..<16, with: Data(watch).prefix(7))
        iv[7] = iv[7] &+ 1
        return iv
    }

    /// Adds `amount` to bytes 12…15 interpreted as a big-endian Int32 (FileEncryptedGetRequest.incrementIV).
    public static func increment(_ iv: Data, by amount: Int) -> Data {
        var out = iv
        var n = (UInt32(out[12]) << 24) | (UInt32(out[13]) << 16) | (UInt32(out[14]) << 8) | UInt32(out[15])
        n = n &+ UInt32(truncatingIfNeeded: amount)
        out[12] = UInt8(n >> 24); out[13] = UInt8((n >> 16) & 0xFF); out[14] = UInt8((n >> 8) & 0xFF); out[15] = UInt8(n & 0xFF)
        return out
    }
}

/// `[04][handle LE]`, the close FilePut sends after a good upload. A failed upload (CRC mismatch) is left
/// open on the watch — Gadgetbridge just throws — and the next put-init to that handle then returns
/// SOCKET_ALREADY_OPEN (hardware, 2026-12-14), so this closes it before retrying. Any status is accepted.
public final class FileCloseRequest: FossilRequest {
    public let handle: WatchFileHandle
    public let name: String
    public var timeout: TimeInterval = 5

    public init(_ handle: WatchFileHandle) {
        self.handle = handle
        self.name = "FileClose \(handle)"
    }

    public func start(_ ctx: SessionContext) throws -> RequestStep<Void> {
        var w = ByteWriter(capacity: 3)
        w.u8(0x04)
        w.u16(handle.rawValue)
        return .pending([OutgoingWrite(.fileOperations, w.data)])
    }

    public func handle(_ n: WatchNotification, _ ctx: SessionContext) throws -> RequestStep<Void> {
        guard n.characteristic == .fileOperations, n.value.count == 4, n.value.byte(0) & 0x0F == 4 else { return .wait }
        if n.value.byte(3) != 0 { FossilLog.debug("FileTransfer", "\(name): status \(ResultCode.describe(n.value.byte(3)))") }
        return .done((), [])
    }
}
