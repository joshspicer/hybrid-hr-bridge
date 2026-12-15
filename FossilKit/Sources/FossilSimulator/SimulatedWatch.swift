import Foundation
import FossilKit

/// A software Hybrid HR: implements the *watch* side of the protocol so the whole stack (requests,
/// session, HybridHRWatch, the iOS app) can run without hardware — in unit tests and in the app's Demo Mode.
///
/// It is deliberately strict where the real watch is strict, so bugs show up here first:
/// * wrapped files must carry the file version advertised in DEVICE_INFO and a valid CRC32C → else VERIFICATION_FAIL (5)
/// * the CONFIGURATION file is only accepted encrypted, with the IV derived from the last auth handshake
/// * encrypted operations require a successful VerifyPrivateKey first
/// * .wapp uploads must parse (header, CRC32C) to be installed
public final class SimulatedWatch: WatchTransport, @unchecked Sendable {
    public let notifications: AsyncStream<WatchNotification>
    public let state: SimulatedWatchState
    let engine: Engine

    /// - Parameters:
    ///   - key: the 16-byte secret key this watch expects.
    ///   - latency: delay before each notification is delivered (BLE-ish pacing for demos).
    public init(key: Data = SimulatedWatch.demoKey, maximumWriteLength: Int = 244,
                firmware: String = "DN1.0.2.22r.v5", latency: TimeInterval = 0, ivSummand: Int = 0x1F) {
        let (stream, continuation) = AsyncStream<WatchNotification>.makeStream()
        notifications = stream
        state = SimulatedWatchState()
        engine = Engine(key: key, mtu: maximumWriteLength, firmware: firmware, latency: latency,
                        ivSummand: ivSummand, output: continuation, state: state)
    }

    /// Key used by Demo Mode. Not a real watch key.
    public static let demoKey = Data(hexString: "000102030405060708090a0b0c0d0e0f")!

    public var maximumWriteLength: Int { get async { engine.mtu } }

    public func write(_ write: OutgoingWrite) async throws {
        try await engine.receive(write)
    }

    /// The simulator doesn't stream heart rate; it only logs the request (so Demo Mode shows it).
    public func setLiveHeartRate(_ on: Bool) async { state.log("live heart rate \(on ? "on" : "off")") }

    public func read(_ characteristic: Characteristic) async throws -> Data {
        await engine.read(characteristic)
    }

    /// Ends the simulated connection (the session sees the notification stream finish).
    public func disconnect() async { await engine.disconnect() }

    // MARK: Watch-initiated events (to exercise the phone's event handling)

    public func pressButton(_ button: Int) async { await engine.pressButton(button) }
    /// Makes the next `count` uploads arrive corrupted (CRC mismatch), as a real watch sometimes does.
    public func corruptNextUploads(_ count: Int) async { await engine.corruptNextUploads(count) }
    public func musicControl(_ command: MusicWatchCommand) async { await engine.emitEvent([0x01, 0x05, 0x00, command.rawValue]) }
    public func dismissNotification(id: UInt32) async {
        var w = ByteWriter(); w.bytes([0x01, 0x04, 0x00]); w.u32(id); w.u8(0x02)
        await engine.emitEvent(Array(w.data))
    }
    public func answerCall(accept: Bool) async { await engine.emitEvent([0x01, 0x04, 0x00, 0x01, 0, 0, 0, accept ? 0 : 1]) }
    public func quickReply(callId: UInt8 = 1, choice: UInt8) async { await engine.emitEvent([0x01, 0x04, 0x00, callId, 0, 0, 0, 0x03, choice]) }
    /// Sends `{"req": {"id": id, <body>}}` from a "watch app".
    public func request(id: Int, _ body: [String: Any]) async {
        var req = body; req["id"] = id
        let json = (try? JSONSerialization.data(withJSONObject: ["req": req], options: [.sortedKeys])) ?? Data()
        await engine.emitEvent([0x01, 0x01, 0x00] + Array(json))
    }
    public func heartRate(_ bpm: UInt8) async { await engine.emit(.heartRate, Data([0x00, bpm])) }
    /// Adds `minutes` of synthetic activity to the next activity sync.
    public func addActivity(minutes: Int) async { await engine.addActivity(minutes: minutes) }
}

/// What the simulated watch is "showing" — for Demo Mode UI and test assertions. Thread-safe snapshot.
public final class SimulatedWatchState: @unchecked Sendable {
    public struct Snapshot: Sendable {
        public var installedApps: [String: Data] = [:]   // identifier → .wapp
        public var activeWatchface = "DefaultWatchface"
        public var lastNotification: (title: String, sender: String, message: String)?
        public var musicInfo: (artist: String, album: String, title: String)?
        public var config: [UInt16: Data] = [:]
        public var json: [String] = []
        public var alarmsFile: Data?
        public var notificationFilters: Data?
        public var notificationIcons: Data?
        public var quickReplies: Data?
        public var backgroundAssets: Data?
        public var log: [String] = []
        public var authenticated = false
    }
    private let lock = NSLock()
    private var value = Snapshot()
    public var onChange: (@Sendable (Snapshot) -> Void)?

    public var snapshot: Snapshot { lock.lock(); defer { lock.unlock() }; return value }

    func update(_ body: (inout Snapshot) -> Void) {
        lock.lock()
        body(&value)
        if value.log.count > 500 { value.log.removeFirst(value.log.count - 500) }
        let copy = value
        lock.unlock()
        onChange?(copy)
    }

    func log(_ line: String) {
        FossilLog.debug("SimWatch", line)
        update { $0.log.append(line) }
    }
}
