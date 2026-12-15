import Foundation

/// AES-128 challenge/response with the watch's secret key. Run before every encrypted file
/// operation: its random numbers seed the file IV. Source: VerifyPrivateKeyRequest.java
///
///   → 3dda0005 [02][01][01][phoneRandom ×8]
///   ← [xx][01][xx][xx][encrypted ×16]       decrypt (CBC, zero IV) → R
///     watchRandom = R[0..<8]; reply with encrypt(R[8..<16] ‖ R[0..<8])
///   → 3dda0005 [02][02][01][encrypted ×16]
///   ← [xx][02][status]                       status 0 = authenticated
public final class VerifyPrivateKeyRequest: FossilRequest {
    public let name = "VerifyPrivateKey"
    public var timeout: TimeInterval = 10
    private var phoneRandom = Data()

    public init() {}

    public func start(_ ctx: SessionContext) throws -> RequestStep<Void> {
        guard let key = ctx.secretKey else { throw FossilError.missingKey }
        guard key.count == 16 else { throw FossilError.invalidKey }
        phoneRandom = AES.randomBytes(8)
        return .pending([OutgoingWrite(.authentication, Data([0x02, 0x01, 0x01]) + phoneRandom)])
    }

    public func handle(_ n: WatchNotification, _ ctx: SessionContext) throws -> RequestStep<Void> {
        guard n.characteristic == .authentication else { return .wait }
        let v = n.value
        guard v.count >= 2 else { throw FossilError.unexpectedResponse("auth \(v.hex)") }
        switch v.byte(1) {
        case 0x01:
            guard v.count >= 20, let key = ctx.secretKey else { throw FossilError.unexpectedResponse("auth challenge of \(v.count) bytes") } // contents not logged: auth randoms
            let decrypted = try AES.cbcDecrypt(v.subdata(in: (v.startIndex + 4)..<(v.startIndex + 20)), key: key)
            let first = decrypted.prefix(8)
            let second = decrypted.suffix(8)
            if Data(second) != phoneRandom {
                // Gadgetbridge doesn't check this; a mismatch usually means a wrong key, but let the watch decide.
                FossilLog.warning("Auth", "Echoed phone random doesn't match — the key is probably wrong")
            }
            ctx.watchRandom = Data(first)
            ctx.phoneRandom = phoneRandom
            let response = try AES.cbcEncrypt(Data(second) + Data(first), key: key)
            return .pending([OutgoingWrite(.authentication, Data([0x02, 0x02, 0x01]) + response)])
        case 0x02:
            guard v.count >= 3 else { throw FossilError.unexpectedResponse("auth result \(v.hex)") }
            let status = v.byte(2)
            guard status == 0 else {
                ctx.watchRandom = nil
                ctx.phoneRandom = nil
                throw FossilError.authenticationRejected(status)
            }
            return .done((), [])
        default:
            return .wait
        }
    }
}

/// Asks whether the watch wants the user to confirm this phone (firmware ≥ 2.22).
/// Source: CheckDeviceNeedsConfirmationRequest.java  → 0005 [01 07]  ← [03 07 x] (x == 0 → needs confirmation)
public final class CheckDeviceNeedsConfirmationRequest: FossilRequest {
    public let name = "CheckNeedsConfirmation"
    public var timeout: TimeInterval = 10
    public init() {}
    public func start(_ ctx: SessionContext) throws -> RequestStep<Bool> { .pending([OutgoingWrite(.authentication, [0x01, 0x07])]) }
    public func handle(_ n: WatchNotification, _ ctx: SessionContext) throws -> RequestStep<Bool> {
        guard n.characteristic == .authentication else { return .wait }
        let v = n.value
        guard v.count == 3, v.byte(0) == 0x03, v.byte(1) == 0x07 else { throw FossilError.unexpectedResponse("needs-confirmation \(v.hex)") }
        return .done(v.byte(2) == 0x00, [])
    }
}

/// Shows a confirmation prompt on the watch (also used as "find my watch" — it vibrates).
/// Source: ConfirmOnDeviceRequest.java → 0005 [02 06 30 75 00 00 00]  ← [03 06 00 x] (x == 1 → confirmed)
/// 0x7530 = 30000 ms prompt timeout.
public final class ConfirmOnDeviceRequest: FossilRequest {
    public let name = "ConfirmOnDevice"
    public var timeout: TimeInterval = 32
    public init() {}
    public func start(_ ctx: SessionContext) throws -> RequestStep<Bool> {
        .pending([OutgoingWrite(.authentication, [0x02, 0x06, 0x30, 0x75, 0x00, 0x00, 0x00])])
    }
    public func handle(_ n: WatchNotification, _ ctx: SessionContext) throws -> RequestStep<Bool> {
        guard n.characteristic == .authentication else { return .wait }
        let v = n.value
        guard v.count == 4, v.byte(0) == 0x03, v.byte(1) == 0x06, v.byte(2) == 0x00 else { throw FossilError.unexpectedResponse("confirm \(v.hex)") }
        return .done(v.byte(3) == 0x01, [])
    }
}

/// Source: CheckDevicePairingRequest.java (→ 0002 [01 16]) and PerformDevicePairingRequest.java (→ 0002 [02 16]).
/// ← [03 16 x], x == 1 → paired.
public final class DevicePairingRequest: FossilRequest {
    public let name: String
    public var timeout: TimeInterval = 15
    private let perform: Bool
    public init(perform: Bool) {
        self.perform = perform
        self.name = perform ? "PerformDevicePairing" : "CheckDevicePairing"
    }
    public func start(_ ctx: SessionContext) throws -> RequestStep<Bool> {
        .pending([OutgoingWrite(.control, [perform ? 0x02 : 0x01, 0x16])])
    }
    public func handle(_ n: WatchNotification, _ ctx: SessionContext) throws -> RequestStep<Bool> {
        guard n.characteristic == .control else { return .wait }
        let v = n.value
        guard v.count == 3, v.byte(0) == 0x03, v.byte(1) == 0x16 else { throw FossilError.unexpectedResponse("pairing \(v.hex)") }
        return .done(v.byte(2) == 0x01, [])
    }
}
