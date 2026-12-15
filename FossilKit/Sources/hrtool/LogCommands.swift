import Foundation
import FossilKit

/// Live and offline views of the app's flight recorder (see the app's FlightRecorder / DevServer+Logs).
enum LogCommands {
    /// Mirror of the app's `LogRecord` JSONL schema.
    struct Record: Decodable {
        var seq: Int?
        var t: String?
        var level: String?
        var kind: String?
        var cat: String?
        var msg: String?
        var dir: String?
        var ch: String?
        var hex: String?
        var req: String?
        var reqId: Int?
        var dur: Double?
        var err: String?
    }

    static let levels = ["trace", "debug", "info", "warning", "error"]

    // MARK: hrtool logs

    static func logs(_ args: Args) async throws {
        let phone = try InstallCommands.Phone(args)
        let follow = args.flags.contains("-f") || args.flags.contains("--follow")
        var query = [URLQueryItem(name: "format", value: "jsonl")]
        if let l = args.options["--level"] {
            guard levels.contains(l) else { throw CLIError("--level must be one of \(levels.joined(separator: ", "))") }
            query.append(.init(name: "level", value: l))
        }
        if args.flags.contains("--packets") { query.append(.init(name: "packets", value: "1")) }
        if let c = args.options["--cat"] { query.append(.init(name: "cat", value: c)) }
        if let g = args.options["--grep"] { query.append(.init(name: "grep", value: g)) }
        let json = args.flags.contains("--json")
        let printer = Printer(color: !json && isatty(STDOUT_FILENO) == 1 && ProcessInfo.processInfo.environment["NO_COLOR"] == nil,
                              hex: args.flags.contains("--bytes"))

        if !follow {
            query.append(.init(name: "lines", value: args.options["--lines"] ?? "300"))
            let data = try await phone.send("GET", "/logs", query: query)
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n") { emit(String(line), json: json, printer) }
            return
        }

        query.append(.init(name: "backlog", value: args.options["--lines"] ?? "50"))
        var attempt = 0
        var lastSeq = 0
        while true {
            do {
                let bytes = try await phone.stream("/logs/stream", query: query)
                if attempt > 0 { printer.note("reconnected") }
                attempt = 0
                for try await line in bytes.lines {
                    // `since` makes the server skip what we already printed (it starts over after an app relaunch).
                    if let seq = seqOf(line) { lastSeq = seq }
                    emit(line, json: json, printer)
                }
                printer.note("stream ended (app closed or backgrounded?) — retrying")
            } catch let e as CLIError {
                throw e
            } catch {
                printer.note("stream error: \(error.localizedDescription) — retrying")
            }
            attempt += 1
            // Resume where we left off: replay anything recorded while disconnected.
            query.removeAll { $0.name == "backlog" || $0.name == "since" }
            query.append(.init(name: "since", value: String(lastSeq)))
            query.append(.init(name: "backlog", value: "5000"))
            try await Task.sleep(nanoseconds: UInt64(min(10, attempt * 2)) * 1_000_000_000)
        }
    }

    private static func seqOf(_ line: String) -> Int? {
        guard let r = line.range(of: "\"seq\":") else { return nil }
        return Int(line[r.upperBound...].prefix { $0.isNumber })
    }

    private static func emit(_ line: String, json: Bool, _ printer: Printer) {
        guard !line.isEmpty else { return }
        if json { print(line); fflush(stdout); return }
        guard let r = try? JSONDecoder().decode(Record.self, from: Data(line.utf8)) else { print(line); return }
        printer.print(r)
    }

    // MARK: hrtool decode

    /// `hrtool decode session.jsonl [--packets] [--level warning] [--grep x] [--req 12]` — read a session
    /// file from a diagnostics bundle. `hrtool decode --hex 030200 --ch 0005 --rx` explains one packet.
    static func decode(_ args: Args) throws {
        if let hex = args.options["--hex"] {
            guard let data = Data(hexString: hex.replacingOccurrences(of: " ", with: "")) else { throw CLIError("--hex must be hex bytes") }
            let chName = args.options["--ch"] ?? "0003"
            guard let ch = Characteristic.allCases.first(where: { $0.description.caseInsensitiveCompare(chName) == .orderedSame || $0.uuid.hasPrefix(chName.lowercased()) }) else {
                throw CLIError("unknown --ch \(chName) (use 0002…0007, HR, BAT, FW…)")
            }
            let dir: TraceDirection = args.flags.contains("--rx") ? .rx : args.flags.contains("--read") ? .read : .tx
            print(PacketDecoder().describe(dir, ch, data))
            return
        }
        guard let path = args.positional.first else {
            throw CLIError("usage: hrtool decode <session.jsonl> [--packets] [--level L] [--grep T] [--req ID] | --hex <bytes> --ch 0003 [--rx]")
        }
        let minLevel = levels.firstIndex(of: args.options["--level"] ?? "trace") ?? 0
        let packets = args.flags.contains("--packets")
        let req = args.options["--req"].flatMap(Int.init)
        let grep = args.options["--grep"]
        let printer = Printer(color: isatty(STDOUT_FILENO) == 1, hex: args.flags.contains("--bytes"))
        let text = try String(contentsOf: url(path), encoding: .utf8)
        var failures: [Record] = []
        var counts: [String: Int] = [:]
        for line in text.split(separator: "\n") {
            guard let r = try? JSONDecoder().decode(Record.self, from: Data(line.utf8)) else { continue }
            counts[r.level ?? "?", default: 0] += 1
            if r.kind == "request", r.err != nil { failures.append(r) }
            if let req, r.reqId != req { continue }
            if r.kind == "packet", !packets, req == nil { continue }
            if r.kind != "packet", (levels.firstIndex(of: r.level ?? "") ?? 0) < minLevel { continue }
            if let grep, !(r.msg ?? "").localizedCaseInsensitiveContains(grep), !(r.hex ?? "").contains(grep.lowercased()) { continue }
            printer.print(r)
        }
        printer.note("records: " + levels.map { "\($0) \(counts[$0] ?? 0)" }.joined(separator: ", "))
        if !failures.isEmpty {
            printer.note("\(failures.count) failed request(s) — `--req <id>` shows every packet of one:")
            for f in failures.suffix(10) { printer.note("  #\(f.reqId ?? 0) \(f.req ?? "?"): \(f.err ?? "")") }
        }
    }

    // MARK: hrtool diag / mark

    static func diag(_ args: Args) async throws {
        let phone = try InstallCommands.Phone(args)
        let out = args.options["-o"] ?? "hybridhr-diagnostics-\(Int(Date().timeIntervalSince1970)).zip"
        let data = try await phone.send("GET", "/diagnostics", timeout: 120)
        try data.write(to: url(out))
        print("✓ saved \(out) (\(data.count / 1024) KB) — logs/*.jsonl open with `hrtool decode`")
    }

    static func mark(_ args: Args) async throws {
        let phone = try InstallCommands.Phone(args)
        _ = try await phone.send("POST", "/mark", body: Data(args.positional.joined(separator: " ").utf8), contentType: "text/plain")
        print("✓ marker added")
    }

    // MARK: Rendering

    struct Printer {
        let color: Bool
        let hex: Bool

        func paint(_ s: String, _ code: String) -> String { color ? "\u{1B}[\(code)m\(s)\u{1B}[0m" : s }

        /// Record times are ISO 8601 in UTC ("2026-12-14T22:54:12.096Z"); show them in this Mac's time zone.
        private static let parser: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f
        }()
        private static let clock: DateFormatter = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "HH:mm:ss.SSS"
            return f
        }()

        func print(_ r: Record) {
            let time = r.t.map { t in Self.parser.date(from: t).map(Self.clock.string) ?? String(t.dropFirst(11).prefix(12)) } ?? ""
            var line: String
            switch r.kind {
            case "packet":
                let arrow = r.dir == "tx" ? "→" : r.dir == "read" ? "⇠" : "←"
                let tag = paint("\(arrow)\(r.ch ?? "")", r.dir == "tx" ? "34" : "36")
                line = "\(paint(time, "2")) \(tag) \(r.msg ?? "")"
                if let req = r.req { line += paint("  ‹\(req)›", "2") }
                if hex, let h = r.hex { line += "\n             " + paint(h, "2") }
                else if let h = r.hex { line += paint("  [\(h.count > 48 ? h.prefix(48) + "…" : Substring(h))]", "2") }
            case "marker":
                line = paint("\(time) ─── \(r.msg ?? "") ───", "1;35")
            default:
                let lvl = r.level ?? "info"
                let code = ["error": "31", "warning": "33", "info": "32", "debug": "2", "trace": "2"][lvl] ?? "0"
                let cat = paint("[\(r.cat ?? "")]", r.kind == "phase" ? "1;34" : r.kind == "event" ? "35" : code)
                let msg = lvl == "error" || lvl == "warning" ? paint(r.msg ?? "", code) : (r.msg ?? "")
                line = "\(paint(time, "2")) \(cat) \(msg)"
            }
            Swift.print(line)
            fflush(stdout)
        }

        func note(_ s: String, prefix: Bool = true) {
            FileHandle.standardError.write(Data((paint((prefix ? "hrtool: " : "") + s, "2") + "\n").utf8))
        }
    }
}

