import Foundation

/// Decorator that records every write, read and notification of the wrapped transport as a
/// `PacketTrace` (with protocol decode and the owning request), plus byte/packet counters.
/// `HybridHRWatch` wraps its transport in one automatically.
public final class TracingTransport: WatchTransport, @unchecked Sendable {
    public let base: WatchTransport
    public let state: TraceState
    public let stats = LinkStats()
    public let notifications: AsyncStream<WatchNotification>
    private let decoder = PacketDecoder()

    public init(_ base: WatchTransport, state: TraceState = TraceState()) {
        self.base = base
        self.state = state
        let (stream, cont) = AsyncStream<WatchNotification>.makeStream()
        notifications = stream
        let upstream = base.notifications
        let decoder = decoder
        let stats = stats
        Task {
            for await n in upstream {
                stats.received(n.value.count)
                TracingTransport.record(.rx, n.characteristic, n.value, state: state, decoder: decoder)
                cont.yield(n)
            }
            FossilTrace.emit(.link("notification stream ended"))
            cont.finish()
        }
    }

    public var maximumWriteLength: Int { get async { await base.maximumWriteLength } }

    public func write(_ write: OutgoingWrite) async throws {
        TracingTransport.record(.tx, write.characteristic, write.data, state: state, decoder: decoder)
        stats.sent(write.data.count)
        try await base.write(write)
    }

    public func setLiveHeartRate(_ on: Bool) async { await base.setLiveHeartRate(on) }

    public func read(_ characteristic: Characteristic) async throws -> Data {
        let value = try await base.read(characteristic)
        stats.received(value.count)
        TracingTransport.record(.read, characteristic, value, state: state, decoder: decoder)
        return value
    }

    private static func record(_ dir: TraceDirection, _ c: Characteristic, _ data: Data, state: TraceState, decoder: PacketDecoder) {
        guard FossilTrace.handler != nil else { return }
        let owner = state.current
        var summary = decoder.describe(dir, c, data)
        var logged = data
        if let hidden = secretPayload(c, data) {
            logged = data.prefix(3)
            summary += " (\(hidden) secret bytes not logged)"
        }
        FossilTrace.emit(.packet(PacketTrace(direction: dir, characteristic: c.description, data: logged,
                                             requestId: owner.id, requestName: owner.name, summary: summary)))
    }

    /// VerifyPrivateKeyRequest frames carry the auth randoms (plain or encrypted), which also seed the
    /// file-encryption IV: keep only the 3-byte header in traces, logs and diagnostics bundles.
    static func secretPayload(_ c: Characteristic, _ data: Data) -> Int? {
        guard c == .authentication, data.count > 3 else { return nil }
        switch (data.byte(0), data.byte(1)) {
        case (0x02, 0x01), (0x02, 0x02), (0x03, 0x01): return data.count - 3
        default: return nil
        }
    }
}

/// Link counters for the diagnostics screen.
public final class LinkStats: @unchecked Sendable {
    public struct Snapshot: Sendable {
        public var packetsSent = 0, packetsReceived = 0, bytesSent = 0, bytesReceived = 0
        public var requestsOK = 0, requestsFailed = 0
        public var lastError: String?
    }
    private let lock = NSLock()
    private var value = Snapshot()

    public var snapshot: Snapshot { lock.lock(); defer { lock.unlock() }; return value }

    func sent(_ n: Int) { lock.lock(); value.packetsSent += 1; value.bytesSent += n; lock.unlock() }
    func received(_ n: Int) { lock.lock(); value.packetsReceived += 1; value.bytesReceived += n; lock.unlock() }
    func request(ok: Bool, error: String?) {
        lock.lock()
        if ok { value.requestsOK += 1 } else { value.requestsFailed += 1; value.lastError = error }
        lock.unlock()
    }
}
