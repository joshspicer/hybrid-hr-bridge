import Foundation

/// Explains raw packets in protocol terms for logs ("file put init 0x0800 88 B", "auth result: SUCCESS").
/// The layouts mirror the request implementations in `Requests/` (themselves ports of Gadgetbridge's
/// `requests/fossil*` classes). Unknown frames decode to their hex length only — never guesses.
public struct PacketDecoder: Sendable {
    public init() {}

    public func describe(_ direction: TraceDirection, _ c: Characteristic, _ v: Data) -> String {
        switch (direction, c) {
        case (.tx, .fileOperations): return fileCommand(v)
        case (.rx, .fileOperations): return fileResponse(v)
        case (.tx, .fileData): return v.isEmpty ? "file data (empty)" : "file data \(v.count) B"
        // First byte: packet counter, 0x80 = last (FileGetRequest). In encrypted gets it is only meaningful
        // after decryption, so show it raw instead of guessing.
        case (.rx, .fileData): return v.isEmpty ? "file data (empty)" : String(format: "file data %d B hdr=%02x", v.count, v[v.startIndex])
        case (.tx, .authentication): return authCommand(v)
        case (.rx, .authentication): return authResponse(v)
        case (.tx, .control): return controlCommand(v)
        case (.rx, .control): return controlResponse(v)
        case (.rx, .events): return event(v)
        case (.tx, .events): return eventReply(v)
        case (_, .heartRate):
            return v.count >= 2 ? "heart rate \(v.byte(0) & 0x01 == 0 ? Int(v.byte(1)) : Int(v.u16LE(at: 1))) bpm" : "heart rate ?"
        case (_, .batteryLevel): return v.isEmpty ? "battery ?" : "battery \(v.byte(0))%"
        case (.read, .modelNumber), (.read, .serialNumber), (.read, .firmwareRevision), (.read, .softwareRevision):
            return "\(c) = \"\(String(decoding: v, as: UTF8.self))\""
        default:
            return "\(v.count) B"
        }
    }

    // MARK: 3dda0003

    private func handle(_ v: Data, at i: Int) -> String {
        v.count >= i + 2 ? String(format: "0x%04X", v.u16LE(at: i)) : "?"
    }

    private func status(_ v: Data, at i: Int) -> String {
        v.count > i ? ResultCode.describe(v.byte(i)) : "?"
    }

    private func fileCommand(_ v: Data) -> String {
        guard let op = v.first else { return "empty" }
        switch op {
        case 0x01 where v.count >= 3: return String(format: "file get 0x%02X%02X", v.byte(2), v.byte(1))
        case 0x02 where v.count >= 3: return String(format: "file lookup major 0x%02X", v.byte(2))
        case 0x03 where v.count >= 15: return "file put init \(handle(v, at: 1)) \(v.u32LE(at: 7)) B"
        case 0x04: return "file put close \(handle(v, at: 1))"
        case 0x0B: return "file delete \(handle(v, at: 1))"
        default: return String(format: "file op 0x%02X (%d B)", op, v.count)
        }
    }

    private func fileResponse(_ v: Data) -> String {
        guard let first = v.first else { return "empty" }
        switch first & 0x0F {
        case 0x1 where v.count >= 8: return "get init status=\(status(v, at: 3)) size=\(v.u32LE(at: 4))"
        case 0x2 where v.count >= 8: return "lookup status=\(status(v, at: 3)) size=\(v.u32LE(at: 4))"
        case 0x3: return "put init ack \(handle(v, at: 1)) status=\(status(v, at: 3))"
        case 0x4 where v.count == 4: return "put closed \(handle(v, at: 1)) status=\(status(v, at: 3))"
        case 0x8 where v.count >= 12:
            return "transfer done \(handle(v, at: 1)) status=\(status(v, at: 3)) crc32=\(String(format: "%08x", v.u32LE(at: 8)))"
        case 0x8: return "transfer progress (\(v.count) B)"
        case 0x9: return "file put TIMEOUT reported by watch"
        case 0xB where v.count == 4: return "deleted \(handle(v, at: 1)) status=\(status(v, at: 3))"
        default: return String(format: "file response type 0x%X (%d B)", first & 0x0F, v.count)
        }
    }

    /// Plaintext data packets start with the packet index; 0x80 marks the last one. Encrypted
    /// packets look random, so this is only a hint.

    // MARK: 3dda0005 (VerifyPrivateKeyRequest, CheckDeviceNeedsConfirmation, ConfirmOnDevice)

    private func authCommand(_ v: Data) -> String {
        guard v.count >= 2 else { return "\(v.count) B" }
        switch (v.byte(0), v.byte(1)) {
        case (0x02, 0x01): return "auth start (phone random)"
        case (0x02, 0x02): return "auth response (encrypted randoms)"
        case (0x01, 0x07): return "check: needs on-watch confirmation?"
        case (0x02, 0x06): return "confirm on watch (vibrate, wait for button)"
        default: return "auth op \(v.prefix(2).hex)"
        }
    }

    private func authResponse(_ v: Data) -> String {
        guard v.count >= 2 else { return "\(v.count) B" }
        switch (v.byte(0), v.byte(1)) {
        case (0x03, 0x01): return "auth challenge from watch"
        case (0x03, 0x02): return "auth result: \(status(v, at: 2))"
        case (0x03, 0x07) where v.count >= 3: return v.byte(2) == 0 ? "confirmation needed: yes" : "confirmation needed: no"
        case (0x03, 0x06) where v.count >= 4: return v.byte(3) == 1 ? "confirmed on watch ✓" : "not confirmed on watch"
        default: return "auth reply \(v.prefix(2).hex)"
        }
    }

    // MARK: 3dda0002

    private func controlCommand(_ v: Data) -> String {
        guard v.count >= 2 else { return "\(v.count) B" }
        switch (v.byte(0), v.byte(1)) {
        case (0x01, 0x16): return "check pairing"
        case (0x02, 0x16): return "perform pairing"
        default: return "control \(v.prefix(2).hex) (\(v.count) B)"
        }
    }

    private func controlResponse(_ v: Data) -> String {
        if v.count == 3, v.byte(0) == 0x03, v.byte(1) == 0x16 { return v.byte(2) == 1 ? "paired: yes" : "paired: no" }
        return "control reply \(v.prefix(2).hex) (\(v.count) B)"
    }

    // MARK: 3dda0006

    private func event(_ v: Data) -> String {
        guard let e = WatchEvent.parseEvent(v) else { return "event (\(v.count) B)" }
        switch e {
        case .request(let r): return "watch request #\(r.id): \(r.rawJSON)"
        default: return "event \(e)"
        }
    }

    private func eventReply(_ v: Data) -> String {
        guard v.count >= 3 else { return "\(v.count) B" }
        switch (v.byte(0), v.byte(1)) {
        case (0x02, 0x05): return "music command 0x\(String(format: "%02X", v.byte(2)))"
        case (0x02, 0x04): return "call/quick-reply confirmation"
        default: return "event reply \(v.prefix(2).hex)"
        }
    }
}
