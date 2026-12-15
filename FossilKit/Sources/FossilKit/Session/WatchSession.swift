import Foundation

/// Serial request executor — the Swift counterpart of FossilWatchAdapter.queueWrite / queueNextRequest.
///
/// * Exactly one `FossilRequest` is active at a time; it receives every notification on 0002…0005.
/// * Notifications are consumed in order from the transport, one at a time.
/// * Notifications on 3dda0006 (events), heart rate and anything arriving while idle are forwarded to
///   `unsolicited` for the higher layers.
/// * `transaction` holds the queue across several requests — used for "authenticate, then do the
///   encrypted thing" so nothing can sneak in between and consume the fresh random numbers
///   (Gadgetbridge achieves the same with `queueWrite(request, prioritise: true)`).
public actor WatchSession {
    public nonisolated let transport: WatchTransport
    public nonisolated let context = SessionContext()
    public nonisolated let unsolicited: AsyncStream<WatchNotification>
    private let unsolicitedContinuation: AsyncStream<WatchNotification>.Continuation

    private var active: ActiveRequest?
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var closed = false
    private var pump: Task<Void, Never>?
    /// Attributes packets to requests when the transport is a `TracingTransport`.
    private nonisolated let trace: TraceState?

    public init(transport: WatchTransport, trace: TraceState? = nil) {
        self.transport = transport
        self.trace = trace ?? (transport as? TracingTransport)?.state
        (unsolicited, unsolicitedContinuation) = AsyncStream<WatchNotification>.makeStream()
    }

    /// Link counters, when the transport is a `TracingTransport`.
    public nonisolated var stats: LinkStats? { (transport as? TracingTransport)?.stats }

    /// Starts consuming the transport's notifications. Call once after creating the session.
    public func start() async {
        context.maximumWriteLength = await transport.maximumWriteLength
        guard pump == nil else { return }
        let stream = transport.notifications
        pump = Task { [weak self] in
            for await n in stream {
                guard let self else { return }
                await self.dispatch(n)
            }
            await self?.linkClosed()
        }
    }

    public var isClosed: Bool { closed }

    /// Refreshes the cached maximum write length (MTU can change after connection).
    public func refreshWriteLength() async {
        context.maximumWriteLength = await transport.maximumWriteLength
    }

    // MARK: - Public API

    /// Runs one request with exclusive access to the link.
    public func perform<R: FossilRequest>(_ request: R) async throws -> R.Output {
        try await transaction { try await $0.run(request) }
    }

    /// Authenticates (fresh randoms) and runs an encrypted request without anything in between.
    /// Equivalent of FossilHRWatchAdapter.queueWrite(FileEncryptedInterface).
    public func performEncrypted<R: FossilRequest>(_ request: R) async throws -> R.Output {
        try await transaction { session in
            try await session.run(VerifyPrivateKeyRequest())
            return try await session.run(request)
        }
    }

    /// Holds the request queue while `body` runs several requests via `run(_:)`.
    public func transaction<T>(_ body: (WatchSession) async throws -> T) async throws -> T {
        guard !closed else { throw FossilError.notConnected }
        await acquire()
        defer { release() }
        guard !closed else { throw FossilError.notConnected }
        return try await body(self)
    }

    /// Runs a request. Only call inside `transaction`.
    public func run<R: FossilRequest>(_ request: R) async throws -> R.Output {
        guard !closed else { throw FossilError.notConnected }
        let ctx = context
        let started = Date()
        // Request spans are reported through FossilTrace (the app records them; hrtool prints failures).
        let traceId = trace?.begin(request.name) ?? 0
        FossilTrace.emit(.requestStarted(id: traceId, name: request.name))
        do {
            let output = try await execute(request, ctx)
            let elapsed = Date().timeIntervalSince(started)
            trace?.end(traceId)
            stats?.request(ok: true, error: nil)
            FossilTrace.emit(.requestFinished(id: traceId, name: request.name, duration: elapsed, error: nil))
            return output
        } catch {
            let elapsed = Date().timeIntervalSince(started)
            trace?.end(traceId)
            stats?.request(ok: false, error: "\(request.name): \(error.localizedDescription)")
            FossilTrace.emit(.requestFinished(id: traceId, name: request.name, duration: elapsed, error: error.localizedDescription))
            throw error
        }
    }

    private func execute<R: FossilRequest>(_ request: R, _ ctx: SessionContext) async throws -> R.Output {
        try await withCheckedThrowingContinuation { cont in
            let box = ActiveRequest(name: request.name)
            box.onWrite = { request.wrote($0) }
            box.onFail = { cont.resume(throwing: $0) }
            box.step = { n in
                switch try request.handle(n, ctx) {
                case .pending(let writes): return (writes, nil)
                case .done(let out, let writes): return (writes, { cont.resume(returning: out) })
                }
            }
            self.active = box
            do {
                switch try request.start(ctx) {
                case .pending(let writes): Task { await self.execute(box, writes, completion: nil) }
                case .done(let out, let writes): Task { await self.execute(box, writes, completion: { cont.resume(returning: out) }) }
                }
            } catch {
                self.finish(box, error: error)
                return
            }
            // Inactivity timeout: the request fails only after `timeout` seconds with no packet in
            // either direction, so long transfers on a small MTU are not cut off while progressing.
            let timeout = request.timeout
            Task { [weak self] in
                while true {
                    let wait = max(0.05, timeout - Date().timeIntervalSince(box.lastActivity))
                    try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                    if box.finished { return }
                    if Date().timeIntervalSince(box.lastActivity) >= timeout {
                        await self?.expire(box)
                        return
                    }
                }
            }
        }
    }

    /// Plain characteristic read (Device Information Service etc.).
    public func read(_ characteristic: Characteristic) async throws -> Data {
        try await transport.read(characteristic)
    }

    /// Ends the session: fails the active request and every queued one.
    public func close() {
        linkClosed()
    }

    // MARK: - Internals

    private func dispatch(_ n: WatchNotification) async {
        switch n.characteristic {
        case .events, .heartRate, .batteryLevel, .unknown7:
            unsolicitedContinuation.yield(n)
            return
        default: break
        }
        guard let box = active, !box.finished else {
            unsolicitedContinuation.yield(n)
            return
        }
        box.lastActivity = Date()
        do {
            let (writes, completion) = try box.step(n)
            await execute(box, writes, completion: completion)
        } catch {
            FossilLog.error("Session", "\(box.name) failed: \(error.localizedDescription)")
            finish(box, error: error)
        }
    }

    /// Gap between file-data packets (see execute). 15 ms still corrupted a 21 KB upload on hardware
    /// (2026-12-14), so it's about one BLE connection interval; a retry after a failed upload doubles it.
    public static let defaultFileDataGap: UInt64 = 30_000_000
    public private(set) var fileDataGap: UInt64 = WatchSession.defaultFileDataGap
    public func setFileDataGap(_ ns: UInt64) { fileDataGap = ns }

    private func execute(_ box: ActiveRequest, _ writes: [OutgoingWrite], completion: (() -> Void)?) async {
        do {
            for (i, w) in writes.enumerated() {
                if box.finished { return }
                // File data is paced like Android sends it (Gadgetbridge queues each write behind the
                // previous one's callback). iOS will hand the radio ~12 KB in one burst, which the
                // watch received corrupted (CRC mismatch, 21 KB watchface, fw VA0.0.3.0r.v21); small
                // uploads that fit in one burst were fine.
                if w.characteristic == .fileData, i > 0 { try? await Task.sleep(nanoseconds: fileDataGap) }
                try await transport.write(w)
                box.lastActivity = Date()
                box.onWrite?(w)
            }
        } catch {
            finish(box, error: error)
            return
        }
        if let completion, !box.finished {
            box.finished = true
            if active === box { active = nil }
            completion()
        }
    }

    private func expire(_ box: ActiveRequest) {
        guard !box.finished else { return }
        FossilLog.error("Session", "\(box.name) timed out")
        finish(box, error: FossilError.timeout(box.name))
    }

    private func finish(_ box: ActiveRequest, error: Error) {
        guard !box.finished else { return }
        box.finished = true
        if active === box { active = nil }
        box.onFail?(error)
    }

    private func linkClosed() {
        guard !closed else { return }
        closed = true
        if let box = active { finish(box, error: FossilError.notConnected) }
        unsolicitedContinuation.finish()
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() } // they will observe `closed` and throw
    }

    private func acquire() async {
        if !locked {
            locked = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty {
            locked = false
        } else {
            waiters.removeFirst().resume() // hand the lock over
        }
    }
}

private final class ActiveRequest: @unchecked Sendable {
    let name: String
    var finished = false
    var lastActivity = Date()
    var onWrite: ((OutgoingWrite) -> Void)?
    var step: ((WatchNotification) throws -> ([OutgoingWrite], (() -> Void)?))!
    var onFail: ((Error) -> Void)?
    init(name: String) { self.name = name }
}
