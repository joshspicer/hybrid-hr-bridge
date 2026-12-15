import Foundation
import os
import FossilKit

/// One line of the flight recorder. Serialized as JSONL in session files and over the dev server.
nonisolated struct LogRecord: Codable, Identifiable, Sendable, Hashable {
    enum Level: String, Codable, CaseIterable, Comparable, Sendable {
        case trace, debug, info, warning, error
        static func < (a: Level, b: Level) -> Bool { a.rank < b.rank }
        var rank: Int { Self.allCases.firstIndex(of: self)! }
        var symbol: String { ["·", "D", "I", "W", "E"][rank] }
    }
    enum Kind: String, Codable, Sendable { case log, packet, request, phase, event, marker }

    var seq: Int
    var t: Date
    var level: Level
    var kind: Kind
    var cat: String
    var msg: String
    // packet
    var dir: String?
    var ch: String?
    var hex: String?
    // request / packet attribution
    var req: String?
    var reqId: Int?
    var dur: Double?
    var err: String?

    var id: Int { seq }

    /// Compact single-line form used by the text log, `/logs?format=text` and `hrtool logs`.
    var line: String {
        let time = LogRecord.timeFormatter.string(from: t)
        switch kind {
        case .packet:
            let arrow = dir == "tx" ? "→" : dir == "read" ? "⇠" : "←"
            return "\(time) \(level.symbol) \(arrow)\(ch ?? "?") \(msg)  [\(hex ?? "")]" + (req.map { "  ‹\($0)›" } ?? "")
        case .request:
            return "\(time) \(level.symbol) [\(cat)] \(msg)"
        default:
            return "\(time) \(level.symbol) [\(cat)] \(msg)"
        }
    }

    static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()
}

/// Always-on recorder for everything the app and protocol do. Thread-safe; cheap to call from any thread.
///
/// Sinks (inspired by Gadgetbridge's file log, nRF Logger sessions and Apple's unified logging):
/// 1. **Unified logging** (`os.Logger`, subsystem = bundle id): stream live from a Mac with Console.app.
/// 2. **Session file**: `Documents/Logs/session-<date>.jsonl`, one per launch, last 20 kept, visible in Files.
/// 3. **Memory ring buffer** for the in-app viewer (batched to the main actor).
/// 4. **Live subscribers** (dev server `/logs/stream` → `hrtool logs -f`).
nonisolated final class FlightRecorder: @unchecked Sendable {
    static let shared = FlightRecorder()

    static let subsystem = Bundle.main.bundleIdentifier ?? "com.joshspicer.hybridHRBridge"
    let logsDirectory: URL
    private(set) var sessionFile: URL

    private let queue = DispatchQueue(label: "FlightRecorder", qos: .utility)
    private var seq = 0
    private var file: FileHandle?
    private var written = 0
    private var pendingWrite = Data()
    private var loggers: [String: Logger] = [:]
    /// Protocol requests as Instruments intervals (os_signpost "Requests" category).
    private let signposter = OSSignposter(subsystem: FlightRecorder.subsystem, category: "Requests")
    private var openIntervals: [Int: OSSignpostIntervalState] = [:]
    private var subscribers: [UUID: (LogRecord) -> Void] = [:]
    private var ring: [LogRecord] = []
    private var uiBatch: [LogRecord] = []
    private var uiFlushScheduled = false
    /// Receives batches of records on the main actor (LogManager).
    var onBatch: (@MainActor ([LogRecord]) -> Void)?

    static let maxSessionBytes = 40 * 1024 * 1024
    static let keepSessions = 20
    static let ringSize = 20_000
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601WithFractionalSeconds
        return e
    }()

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        logsDirectory = docs.appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        sessionFile = logsDirectory.appendingPathComponent("session-\(f.string(from: Date())).jsonl")
        FileManager.default.createFile(atPath: sessionFile.path, contents: nil)
        file = try? FileHandle(forWritingTo: sessionFile)
        pruneOldSessions()
    }
    /// A flush is scheduled ~1 s after the first unwritten record (a crash loses at most that), instead
    /// of a repeating timer that would wake the process every second even when nothing was logged.
    private var fileFlushScheduled = false

    // MARK: Recording

    func record(_ level: LogRecord.Level, _ kind: LogRecord.Kind, _ cat: String, _ msg: String,
                dir: String? = nil, ch: String? = nil, hex: String? = nil,
                req: String? = nil, reqId: Int? = nil, dur: Double? = nil, err: String? = nil) {
        let now = Date()
        queue.async {
            self.seq += 1
            let r = LogRecord(seq: self.seq, t: now, level: level, kind: kind, cat: cat, msg: msg,
                              dir: dir, ch: ch, hex: hex, req: req, reqId: reqId, dur: dur, err: err)
            self.unified(r)
            self.appendToFile(r)
            self.ring.append(r)
            if self.ring.count > Self.ringSize { self.ring.removeFirst(self.ring.count - Self.ringSize) }
            for s in self.subscribers.values { s(r) }
            self.enqueueForUI(r)
        }
    }

    /// Feeds FossilKit's structured trace into the recorder.
    func record(_ e: TraceEvent) {
        switch e {
        case .packet(let p):
            record(.trace, .packet, "BLE", p.summary, dir: p.direction.rawValue, ch: p.characteristic,
                   hex: p.data.hex, req: p.requestName, reqId: p.requestId)
        case .requestStarted(let id, let name):
            queue.async {
                self.openIntervals[id] = self.signposter.beginInterval("request", id: self.signposter.makeSignpostID(), "\(name, privacy: .public)")
            }
            record(.debug, .request, "Request", "▶︎ \(name)", req: name, reqId: id)
        case .requestFinished(let id, let name, let d, let error):
            queue.async {
                if let state = self.openIntervals.removeValue(forKey: id) {
                    self.signposter.endInterval("request", state, "\(error == nil ? "ok" : "failed", privacy: .public)")
                }
            }
            let ms = Int(d * 1000)
            if let error {
                record(.warning, .request, "Request", "✘ \(name) \(ms) ms — \(error)", req: name, reqId: id, dur: d, err: error)
            } else {
                record(.debug, .request, "Request", "✔︎ \(name) \(ms) ms", req: name, reqId: id, dur: d)
            }
        case .phase(let p): record(.info, .phase, "Phase", p)
        case .link(let s): record(.info, .log, "Link", s)
        case .event(let s): record(.info, .event, "Event", s)
        }
    }

    // MARK: Sinks

    private func unified(_ r: LogRecord) {
        let logger = loggers[r.cat] ?? {
            let l = Logger(subsystem: Self.subsystem, category: r.cat)
            loggers[r.cat] = l
            return l
        }()
        // Secrets are never logged, so messages are public (otherwise Console shows <private>).
        let text = r.kind == .packet ? "\(r.dir ?? "") \(r.ch ?? "") \(r.msg) [\(r.hex ?? "")]" : r.msg
        switch r.level {
        case .trace, .debug: logger.debug("\(text, privacy: .public)")
        case .info: logger.info("\(text, privacy: .public)")
        case .warning: logger.warning("\(text, privacy: .public)")
        case .error: logger.error("\(text, privacy: .public)")
        }
    }

    private func appendToFile(_ r: LogRecord) {
        guard written < Self.maxSessionBytes, var data = try? encoder.encode(r) else { return }
        data.append(0x0A)
        pendingWrite.append(data)
        written += data.count
        if written >= Self.maxSessionBytes {
            pendingWrite.append(Data("{\"msg\":\"session log size limit reached — recording to file stopped\"}\n".utf8))
        }
        if pendingWrite.count > 64 * 1024 { flushFile() }
        guard !fileFlushScheduled else { return }
        fileFlushScheduled = true
        queue.asyncAfter(deadline: .now() + 1, qos: .utility) { [weak self] in
            self?.fileFlushScheduled = false
            self?.flushFile()
        }
    }

    private func flushFile() {
        guard !pendingWrite.isEmpty, let file else { return }
        try? file.write(contentsOf: pendingWrite)
        pendingWrite.removeAll(keepingCapacity: true)
    }

    private func enqueueForUI(_ r: LogRecord) {
        uiBatch.append(r)
        guard !uiFlushScheduled else { return }
        uiFlushScheduled = true
        queue.asyncAfter(deadline: .now() + 0.15) {
            let batch = self.uiBatch
            self.uiBatch.removeAll()
            self.uiFlushScheduled = false
            let deliver = self.onBatch
            Task { @MainActor in deliver?(batch) }
        }
    }

    private func pruneOldSessions() {
        let files = sessions().dropFirst(Self.keepSessions)
        files.forEach { try? FileManager.default.removeItem(at: $0) }
    }

    // MARK: Queries

    /// Session files, newest first.
    func sessions() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: logsDirectory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return urls.filter { $0.pathExtension == "jsonl" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// Recent records (newest last), optionally since a sequence number.
    func recent(since: Int = 0, limit: Int = 2000) -> [LogRecord] {
        queue.sync { Array(ring.filter { $0.seq > since }.suffix(limit)) }
    }

    /// Writes buffered data to disk (before exporting).
    func flush() { queue.sync { flushFile() } }

    func subscribe(_ handler: @escaping (LogRecord) -> Void) -> UUID {
        let id = UUID()
        queue.async { self.subscribers[id] = handler }
        return id
    }

    func unsubscribe(_ id: UUID) { queue.async { self.subscribers[id] = nil } }

    func encode(_ r: LogRecord) -> Data { (try? encoder.encode(r)) ?? Data() }

    static func decodeSession(_ url: URL) -> [LogRecord] {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601WithFractionalSeconds
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { try? d.decode(LogRecord.self, from: Data($0.utf8)) }
    }
}

nonisolated extension JSONEncoder.DateEncodingStrategy {
    static let iso8601WithFractionalSeconds = JSONEncoder.DateEncodingStrategy.custom { date, encoder in
        var c = encoder.singleValueContainer()
        try c.encode(ISO8601Format.string(from: date))
    }
}

nonisolated extension JSONDecoder.DateDecodingStrategy {
    static let iso8601WithFractionalSeconds = JSONDecoder.DateDecodingStrategy.custom { decoder in
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let d = ISO8601Format.date(from: s) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bad date \(s)"))
        }
        return d
    }
}

nonisolated enum ISO8601Format {
    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let lock = NSLock()
    static func string(from d: Date) -> String { lock.lock(); defer { lock.unlock() }; return formatter.string(from: d) }
    static func date(from s: String) -> Date? { lock.lock(); defer { lock.unlock() }; return formatter.date(from: s) }
}
