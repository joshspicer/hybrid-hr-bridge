import Foundation

/// Shared mutable state for one connection. Owned and mutated only by `WatchSession` (an actor),
/// requests receive it while they run.
public final class SessionContext: @unchecked Sendable {
    /// 16-byte AES key for this watch (from the Fossil server / Gadgetbridge).
    public var secretKey: Data?
    /// Random numbers from the most recent auth handshake; they seed the AES-CTR IV of encrypted files.
    public var phoneRandom: Data?
    public var watchRandom: Data?
    /// Largest write payload (ATT MTU − 3).
    public var maximumWriteLength: Int = 20
    /// major handle → file format version, from DEVICE_INFO (SupportedFileVersionsInfo.java).
    public var supportedFileVersions: [UInt8: UInt16] = [:]
    /// Rolling index for JSON put requests (FossilHRWatchAdapter.getJsonIndex()).
    var jsonIndex: UInt8 = 0

    public init() {}

    /// Source: SupportedFileVersionsInfo.getSupportedFileVersion — the watch rejects files whose
    /// header carries the wrong format version with VERIFICATION_FAIL.
    public func fileVersion(for handle: WatchFileHandle) -> UInt16 {
        if let v = supportedFileVersions[handle.major] { return v }
        // Gadgetbridge adds these two unconditionally after parsing.
        if handle.major == 0x13 { return 0x0002 }
        if handle.major == 0x15 { return 0x0003 }
        FossilLog.warning("Protocol", "No supported file version known for \(handle); defaulting to 2. Read DEVICE_INFO first.")
        return 0x0002
    }

    func nextJsonHandle() -> WatchFileHandle {
        defer { jsonIndex &+= 1 }
        return WatchFileHandle(major: 0x05, minor: jsonIndex)
    }
}

/// Progress of a request after it handles a notification.
public enum RequestStep<Output> {
    /// Keep waiting for more notifications, after performing these writes (may be empty).
    case pending([OutgoingWrite])
    /// Finished, after performing these writes (may be empty).
    case done(Output, [OutgoingWrite])

    static var wait: RequestStep { .pending([]) }
}

/// A protocol transaction modelled as a synchronous state machine — the same shape as Gadgetbridge's
/// `Request.handleResponse` / `isFinished`, which keeps the ports easy to compare against the Java.
///
/// `WatchSession` serialises requests: only one is active at a time, and it receives every notification
/// arriving on 0002 / 0003 / 0004 / 0005 until it finishes.
/// `SendableMetatype`: requests run inside the `WatchSession` actor, so conformances can't be
/// isolated to another actor (e.g. MainActor in an app with default main-actor isolation).
public protocol FossilRequest: AnyObject, SendableMetatype {
    associatedtype Output
    var name: String { get }
    /// Seconds to wait for completion. Gadgetbridge uses 5 minutes for everything; we prefer to fail faster.
    var timeout: TimeInterval { get }
    func start(_ context: SessionContext) throws -> RequestStep<Output>
    func handle(_ notification: WatchNotification, _ context: SessionContext) throws -> RequestStep<Output>
    /// Called after each of the request's writes reached the transport (progress reporting).
    func wrote(_ write: OutgoingWrite)
}

public extension FossilRequest {
    var name: String { String(describing: type(of: self)) }
    /// Seconds of *inactivity* (no packet either way) before the request fails.
    var timeout: TimeInterval { 30 }
    func wrote(_ write: OutgoingWrite) {}
}

/// Lower nibble of the first byte of a 3dda0003 response identifies its type.
@inline(__always) func responseType(_ value: Data) -> UInt8 { value.isEmpty ? 0xFF : value.byte(0) & 0x0F }

/// A write that expects no response (e.g. MusicControlRequest, QuickReplyConfirmationPutRequest).
public final class FireAndForgetRequest: FossilRequest {
    public let name: String
    private let writes: [OutgoingWrite]

    public init(_ name: String, _ writes: [OutgoingWrite]) {
        self.name = name
        self.writes = writes
    }

    public convenience init(_ name: String, _ characteristic: Characteristic, _ bytes: [UInt8]) {
        self.init(name, [OutgoingWrite(characteristic, bytes)])
    }

    public func start(_ context: SessionContext) throws -> RequestStep<Void> { .done((), writes) }
    public func handle(_ notification: WatchNotification, _ context: SessionContext) throws -> RequestStep<Void> { .done((), []) }
}
