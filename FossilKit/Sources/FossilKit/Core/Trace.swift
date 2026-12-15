import Foundation

/// Structured, machine-readable trace of everything that happens on the link — the "flight recorder"
/// feed. `FossilLog` is for human messages; `FossilTrace` carries typed events (packets with a
/// protocol decode, request spans, phase changes) so the app can filter, time and replay them.
///
/// Inspired by nRF Logger's per-session packet logs and Gadgetbridge's hex logging of every
/// characteristic change, but structured instead of free text.
public enum TraceDirection: String, Codable, Sendable { case tx, rx, read }

public struct PacketTrace: Sendable, Codable {
    public var direction: TraceDirection
    public var characteristic: String          // short name: 0002…0007, HR, BAT, FW…
    public var data: Data
    /// Request that was active when the packet went by (nil = unsolicited).
    public var requestId: Int?
    public var requestName: String?
    /// Human-readable protocol decode, e.g. "file put init 0x0800 len=88".
    public var summary: String
}

public enum TraceEvent: Sendable {
    case packet(PacketTrace)
    case requestStarted(id: Int, name: String)
    case requestFinished(id: Int, name: String, duration: TimeInterval, error: String?)
    case phase(String)
    case link(String)
    case event(String)
}

public enum FossilTrace {
    /// Set by the app to receive trace events. Called from arbitrary threads; keep it cheap.
    nonisolated(unsafe) public static var handler: (@Sendable (TraceEvent) -> Void)?

    @inline(__always) public static func emit(_ event: @autoclosure () -> TraceEvent) {
        guard let handler else { return }
        handler(event())
    }
}

/// Which request currently owns the link — shared between `WatchSession` (writer) and
/// `TracingTransport` (reader) so every packet is attributed to its request.
public final class TraceState: @unchecked Sendable {
    private let lock = NSLock()
    private var _id: Int?
    private var _name: String?
    private var nextId = 1

    public init() {}

    func begin(_ name: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        let id = nextId
        nextId += 1
        _id = id; _name = name
        return id
    }

    func end(_ id: Int) {
        lock.lock(); defer { lock.unlock() }
        if _id == id { _id = nil; _name = nil }
    }

    var current: (id: Int?, name: String?) {
        lock.lock(); defer { lock.unlock() }
        return (_id, _name)
    }
}
