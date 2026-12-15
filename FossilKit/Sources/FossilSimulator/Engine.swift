import Foundation
import FossilKit

/// Watch-side protocol state machine. Byte layouts are the mirror images of the requests in FossilKit
/// (which cite their Gadgetbridge sources).
actor Engine {
    let key: Data
    let mtu: Int
    let firmware: String
    let latency: TimeInterval
    let ivSummand: Int
    let output: AsyncStream<WatchNotification>.Continuation
    let state: SimulatedWatchState
    var content: WatchContent

    // Authentication
    private var phoneRandom = Data()
    private var watchRandom = Data()
    private(set) var authenticated = false
    var needsConfirmation = false

    // Upload in progress
    private struct Upload {
        var handle: WatchFileHandle
        var size: Int
        var received = Data()
        var encrypted: Bool
    }
    private var upload: Upload?
    private var buttonIndex: UInt8 = 0
    private var closed = false

    init(key: Data, mtu: Int, firmware: String, latency: TimeInterval, ivSummand: Int,
         output: AsyncStream<WatchNotification>.Continuation, state: SimulatedWatchState) {
        self.key = key
        self.mtu = mtu
        self.firmware = firmware
        self.latency = latency
        self.ivSummand = ivSummand
        self.output = output
        self.state = state
        content = WatchContent(state: state)
    }

    // MARK: I/O

    func emit(_ c: Characteristic, _ bytes: Data) async {
        guard !closed else { return }
        if latency > 0 { try? await Task.sleep(nanoseconds: UInt64(latency * 1_000_000_000)) }
        output.yield(WatchNotification(c, bytes))
    }
    func emit(_ c: Characteristic, _ bytes: [UInt8]) async { await emit(c, Data(bytes)) }
    func emitEvent(_ bytes: [UInt8]) async { await emit(.events, Data(bytes)) }

    func disconnect() {
        closed = true
        output.finish()
    }

    func pressButton(_ button: Int) async {
        buttonIndex &+= 1
        await emitEvent([0x01, 0x08, buttonIndex] + [UInt8](repeating: 0, count: 6) + [UInt8(button << 4), 0, 0])
    }

    func addActivity(minutes: Int) { content.pendingActivityMinutes += minutes }

    func read(_ c: Characteristic) -> Data {
        switch c {
        case .modelNumber: return Data("DN.1.0".utf8)
        case .serialNumber: return Data("SIM0000001".utf8)
        case .firmwareRevision: return Data(firmware.utf8)
        case .softwareRevision: return Data("4.0.0".utf8)
        case .batteryLevel: return Data([UInt8(content.batteryPercent)])
        default: return Data()
        }
    }

    func receive(_ w: OutgoingWrite) async throws {
        guard !closed else { throw FossilError.notConnected }
        let v = Data(w.data)
        switch w.characteristic {
        case .authentication: await handleAuth(v)
        case .control: await handleControl(v)
        case .fileOperations: await handleFileOp(v)
        case .fileData: await handleFileData(v)
        case .events: state.log("phone → events \(v.hex)")
        default: state.log("write to \(w.characteristic) ignored")
        }
    }

    // MARK: Authentication & pairing (3dda0005 / 3dda0002)

    private func handleAuth(_ v: Data) async {
        guard v.count >= 2 else { return }
        switch (v[0], v[1]) {
        case (0x02, 0x01) where v.count >= 11:
            // VerifyPrivateKeyRequest start: reply with encrypt(watchRandom ‖ phoneRandom)
            phoneRandom = v.subdata(in: 3..<11)
            watchRandom = AES.randomBytes(8)
            authenticated = false
            let challenge = (try? AES.cbcEncrypt(watchRandom + phoneRandom, key: key)) ?? Data(count: 16)
            await emit(.authentication, Data([0x03, 0x01, 0x00, 0x00]) + challenge)
        case (0x02, 0x02) where v.count >= 19:
            let answer = (try? AES.cbcDecrypt(v.subdata(in: 3..<19), key: key)) ?? Data()
            authenticated = answer == phoneRandom + watchRandom
            state.update { $0.authenticated = self.authenticated }
            state.log(authenticated ? "authenticated" : "authentication FAILED (wrong key)")
            await emit(.authentication, [0x03, 0x02, authenticated ? 0x00 : ResultCode.verificationFail.rawValue])
        case (0x01, 0x07):
            await emit(.authentication, [0x03, 0x07, needsConfirmation ? 0x00 : 0x01])
        case (0x02, 0x06):
            state.log("confirm-on-device: vibrating until button press (auto-confirms in 1.5 s)")
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await emit(.authentication, [0x03, 0x06, 0x00, 0x01])
        default:
            state.log("unknown auth command \(v.hex)")
        }
    }

    private func handleControl(_ v: Data) async {
        guard v.count >= 2, v[1] == 0x16 else { return }
        await emit(.control, [0x03, 0x16, 0x01]) // already paired
    }

    // MARK: File operations (3dda0003)

    private func handleFileOp(_ v: Data) async {
        guard let op = v.first else { return }
        switch op {
        case 0x01 where v.count >= 3: await handleGet(WatchFileHandle(major: v[2], minor: v[1]))
        case 0x02 where v.count >= 3: await handleLookup(major: v[2])
        case 0x03 where v.count >= 15: await handlePutStart(v)
        case 0x04 where v.count >= 3:
            leftOpen = nil
            await emit(.fileOperations, Data([0x84]) + v.subdata(in: 1..<3) + Data([0x00]))
        case 0x0B where v.count >= 3: await handleDelete(WatchFileHandle(v.u16LE(at: 1)))
        default: state.log("unknown file op \(v.hex)")
        }
    }

    private func handleLookup(major: UInt8) async {
        let resolved = content.resolve(major: major)
        var reply = ByteWriter()
        reply.u8(0x02); reply.u16(resolved?.rawValue ?? UInt16(major) << 8); reply.u8(0)
        var data = ByteWriter()
        if let resolved { data.u16(resolved.rawValue) }
        reply.u32(UInt32(data.count))
        await emit(.fileOperations, reply.data)
        guard let resolved else { return }
        await stream(data.data, handle: resolved, encrypted: false)
    }

    private func handleGet(_ handle: WatchFileHandle) async {
        let encrypted = WatchContent.encryptedMajors.contains(handle.major)
        guard let file = content.file(for: handle), !(encrypted && !authenticated) else {
            let status: UInt8 = encrypted && !authenticated ? ResultCode.firmwareInternalNotAuthenticate.rawValue
                                                            : ResultCode.firmwareInternalErrorNotFound.rawValue
            await emit(.fileOperations, [0x01, handle.minor, handle.major, status, 0, 0, 0, 0])
            return
        }
        var reply = ByteWriter()
        reply.bytes([0x01, handle.minor, handle.major, 0x00]); reply.u32(UInt32(file.count))
        await emit(.fileOperations, reply.data)
        await stream(file, handle: handle, encrypted: encrypted)
    }

    /// Sends `[flags][chunk]` packets (flags = index, 0x80 on the last one), optionally AES-CTR encrypted with
    /// IV = base + summand·n — the phone discovers the summand on packet 1 (FileEncryptedGetRequest).
    private func stream(_ file: Data, handle: WatchFileHandle, encrypted: Bool) async {
        let chunk = max(1, mtu - 1)
        var offset = 0, index = 0
        let base = encrypted ? (try? EncryptedIV.base(phoneRandom: phoneRandom, watchRandom: watchRandom)) : nil
        repeat {
            let len = min(chunk, file.count - offset)
            let last = offset + len >= file.count
            var packet = Data([UInt8(index & 0x7F) | (last ? 0x80 : 0)]) + file.subdata(in: offset..<(offset + len))
            if let base {
                packet = (try? AES.ctr(packet, key: key, iv: EncryptedIV.increment(base, by: ivSummand * index))) ?? packet
            }
            await emit(.fileData, packet)
            offset += len
            index += 1
        } while offset < file.count
        var done = ByteWriter()
        done.u8(0x08); done.u16(handle.rawValue); done.u8(0); done.u32(0); done.u32(CRC32.checksum(file))
        await emit(.fileOperations, done.data)
    }

    private func handlePutStart(_ v: Data) async {
        let handle = WatchFileHandle(v.u16LE(at: 1))
        let size = Int(v.u32LE(at: 7))
        let encrypted = WatchContent.encryptedMajors.contains(handle.major)
        if encrypted && !authenticated {
            await emit(.fileOperations, Data([0x03]) + v.subdata(in: 1..<3) + Data([ResultCode.firmwareInternalNotAuthenticate.rawValue, 0]))
            return
        }
        if leftOpen == handle { // a damaged upload that was never closed, as on a real watch
            await emit(.fileOperations, Data([0x03]) + v.subdata(in: 1..<3) + Data([ResultCode.firmwareInternalErrorSocketAlreadyOpen.rawValue, 0]))
            return
        }
        upload = Upload(handle: handle, size: size, encrypted: encrypted)
        await emit(.fileOperations, Data([0x03]) + v.subdata(in: 1..<3) + Data([0x00, 0x00]))
    }

    /// Uploads still to corrupt (fault injection for tests).
    var corruptUploads = 0
    /// A damaged upload stays open until closed; starting another one on it fails (SOCKET_ALREADY_OPEN).
    var leftOpen: WatchFileHandle?
    func corruptNextUploads(_ n: Int) { corruptUploads = n }

    private func handleFileData(_ v: Data) async {
        guard var up = upload, !v.isEmpty else { return }
        var packet = v
        if up.encrypted, let iv = try? EncryptedIV.base(phoneRandom: phoneRandom, watchRandom: watchRandom) {
            packet = (try? AES.ctr(v, key: key, iv: iv)) ?? v // same IV for every packet (FileEncryptedPutRequest)
        }
        up.received.append(packet.dropFirst())
        upload = up
        guard up.received.count >= up.size else { return }
        upload = nil
        if corruptUploads > 0 {
            // As seen on a real watch: the transfer "succeeds" but its CRC doesn't match, and nothing is stored.
            corruptUploads -= 1
            leftOpen = up.handle
            var bad = up.received; bad[bad.startIndex] ^= 0xFF
            var ack = ByteWriter()
            ack.u8(0x08); ack.u16(up.handle.rawValue); ack.u8(0); ack.u32(0); ack.u32(CRC32.checksum(bad))
            state.log("upload to \(up.handle) corrupted on purpose")
            return await emit(.fileOperations, ack.data)
        }
        let status = content.store(up.received, handle: up.handle, encrypted: up.encrypted)
        var ack = ByteWriter()
        ack.u8(0x08); ack.u16(up.handle.rawValue); ack.u8(status.rawValue); ack.u32(0); ack.u32(CRC32.checksum(up.received))
        await emit(.fileOperations, ack.data)
    }

    private func handleDelete(_ handle: WatchFileHandle) async {
        let ok = content.delete(handle)
        var w = ByteWriter()
        w.u8(0x8B); w.u16(handle.rawValue); w.u8(ok ? 0 : ResultCode.firmwareInternalErrorNotFound.rawValue)
        await emit(.fileOperations, w.data)
    }
}
