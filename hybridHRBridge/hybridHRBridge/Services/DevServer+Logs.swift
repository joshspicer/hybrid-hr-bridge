import Foundation
import Network

/// Which flight-recorder records a log request wants (query parameters shared by `/logs` and `/logs/stream`).
nonisolated struct LogFilter: Sendable {
    var minLevel: LogRecord.Level = .debug
    var packets = false
    var categories: Set<String> = []
    var grep: String?
    var since = 0
    var jsonl = false

    /// `since` beyond the newest record means the client saw a previous launch: start over.
    mutating func resetSinceIfFromPreviousLaunch() {
        if since > (FlightRecorder.shared.recent(limit: 1).last?.seq ?? 0) { since = 0 }
    }

    init(query: [String: String]) {
        if let l = query["level"].flatMap(LogRecord.Level.init(rawValue:)) { minLevel = l }
        packets = ["1", "true", "yes"].contains(query["packets"] ?? "")
        if let c = query["cat"], !c.isEmpty { categories = Set(c.split(separator: ",").map(String.init)) }
        grep = query["grep"].flatMap { $0.isEmpty ? nil : $0 }
        since = Int(query["since"] ?? "") ?? 0
        jsonl = query["format"] == "jsonl"
    }

    func matches(_ r: LogRecord) -> Bool {
        if r.kind == .packet { guard packets else { return false } }
        else if r.level < minLevel && r.kind != .marker { return false }
        if !categories.isEmpty, !categories.contains(r.cat) { return false }
        if let grep, !r.line.localizedCaseInsensitiveContains(grep) { return false }
        return true
    }

    func render(_ r: LogRecord) -> Data {
        if jsonl {
            var d = FlightRecorder.shared.encode(r)
            d.append(0x0A)
            return d
        }
        return Data((r.line + "\n").utf8)
    }
}

extension DevServer {
    func recentLogs(_ req: HTTPRequest) -> HTTPResponse {
        var filter = LogFilter(query: req.query)
        filter.resetSinceIfFromPreviousLaunch()
        let lines = Int(req.query["lines"] ?? "") ?? 500
        let records = FlightRecorder.shared.recent(since: filter.since, limit: 20_000).filter(filter.matches).suffix(lines)
        var body = Data()
        records.forEach { body.append(filter.render($0)) }
        return HTTPResponse(status: 200, contentType: filter.jsonl ? "application/x-ndjson" : "text/plain; charset=utf-8", body: body)
    }

    /// Streams records as they happen. No Content-Length: the response ends when either side closes.
    /// `backlog=N` first replays the last N matching records so you see what led up to now.
    func startStream(_ conn: NWConnection, _ req: HTTPRequest) {
        guard authorized(req) else {
            conn.send(content: HTTPResponse.text(401, "missing or wrong token\n").encoded(),
                      completion: .contentProcessed { _ in conn.cancel() })
            return
        }
        var filter = LogFilter(query: req.query)
        filter.resetSinceIfFromPreviousLaunch()
        let recorder = FlightRecorder.shared
        log.info("DevServer", "log stream opened (\(conn.endpoint))")

        var head = Data("HTTP/1.1 200 OK\r\nContent-Type: \(filter.jsonl ? "application/x-ndjson" : "text/plain; charset=utf-8")\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n".utf8)
        let backlog = Int(req.query["backlog"] ?? "") ?? 0
        if backlog > 0 {
            recorder.recent(since: filter.since, limit: 20_000).filter(filter.matches).suffix(backlog).forEach { head.append(filter.render($0)) }
        }
        conn.send(content: head, completion: .contentProcessed { _ in })

        let stream = LogStream(conn: conn)
        let id = recorder.subscribe { r in
            guard filter.matches(r) else { return }
            stream.send(filter.render(r))
        }
        stream.onClose = {
            recorder.unsubscribe(id)
            Task { @MainActor in log.info("DevServer", "log stream closed") }
        }
        conn.stateUpdateHandler = { state in
            switch state {
            case .failed, .cancelled: stream.close()
            default: break
            }
        }
        // Detect the client going away (a read returning EOF) even when no records are flowing.
        stream.watchForEOF()
    }
}

/// Back-pressure-aware writer for one streaming connection: drops records (with a note) rather than
/// buffering without bound if the client stops reading.
nonisolated final class LogStream: @unchecked Sendable {
    private let conn: NWConnection
    private let lock = NSLock()
    private var inFlight = 0
    private var dropped = 0
    private var closed = false
    var onClose: (@Sendable () -> Void)?

    init(conn: NWConnection) { self.conn = conn }

    func send(_ data: Data) {
        lock.lock()
        if closed { lock.unlock(); return }
        if inFlight > 2000 { dropped += 1; lock.unlock(); return }
        var payload = data
        if dropped > 0 {
            payload = Data("… \(dropped) records dropped (client too slow)\n".utf8) + data
            dropped = 0
        }
        inFlight += 1
        lock.unlock()
        conn.send(content: payload, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.lock.lock(); self.inFlight -= 1; self.lock.unlock()
            if error != nil { self.close() }
        })
    }

    func watchForEOF() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, done, error in
            if done || error != nil { self?.close() } else { self?.watchForEOF() }
        }
    }

    func close() {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        closed = true
        lock.unlock()
        onClose?()
        conn.cancel()
    }
}
