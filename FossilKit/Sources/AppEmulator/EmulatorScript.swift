import Foundation

/// A tiny step language for driving the emulator, used by `hrtool emulate --do "…"` and by
/// `tests/*.hrtest` files (one step per line, `#` comments):
///
///     open                     close
///     press top|middle|bottom  hold top|middle|bottom
///     event flick_away         wait 2s | 500ms | 1m
///     config key=value …       set hr_bpm=80 …         (phone config push / firmware `common` values)
///     expect text "Counter 1"  expect no-text "Error"
///     expect request log       expect no-request
///     expect hands 270 90      expect value count=1
///     expect open | closed     expect opened <app>     snapshot name.png
///     @start 2026-12-14 07:00  (virtual start time, local; append Z for UTC)
public enum EmulatorStep: Equatable {
    case open, close
    case press(AppEmulator.Button, hold: Bool)
    case event(String)
    case wait(ms: Int)
    case config([String: String])
    case set([String: String])
    case expectText(String, present: Bool)
    case expectImage(String, present: Bool)
    case expectRequest(String?)     // nil = any
    case expectNoRequest
    case expectHands(Double, Double)
    case expectValue(path: String, json: String)
    case expectOpen(Bool)
    case expectOpened(String)
    case snapshot(String)

    public static func parse(_ line: String) throws -> EmulatorStep? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return nil }
        let words = tokenize(trimmed)
        let rest = Array(words.dropFirst())
        func arg(_ i: Int) throws -> String {
            guard i < rest.count else { throw EmulatorError("“\(trimmed)”: missing argument") }
            return rest[i]
        }
        func pairs() -> [String: String] {
            var out: [String: String] = [:]
            for w in rest { let p = w.split(separator: "=", maxSplits: 1); if p.count == 2 { out[String(p[0])] = String(p[1]) } }
            return out
        }
        switch words.first?.lowercased() {
        case "open": return .open
        case "close": return .close
        case "press", "hold":
            guard let b = AppEmulator.Button(rawValue: try arg(0).lowercased()) else { throw EmulatorError("“\(trimmed)”: button is top, middle or bottom") }
            return .press(b, hold: words[0].lowercased() == "hold")
        case "event": return .event(try arg(0))
        case "wait": return .wait(ms: try duration(try arg(0)))
        case "config": return .config(pairs())
        case "set": return .set(pairs())
        case "snapshot": return .snapshot(try arg(0))
        case "expect":
            switch try arg(0).lowercased() {
            case "text": return .expectText(try arg(1), present: true)
            case "no-text": return .expectText(try arg(1), present: false)
            case "image": return .expectImage(try arg(1), present: true)
            case "no-image": return .expectImage(try arg(1), present: false)
            case "request": return .expectRequest(rest.count > 1 ? rest[1] : nil)
            case "no-request": return .expectNoRequest
            case "hands":
                guard let h = Double(try arg(1)), let m = Double(try arg(2)) else {
                    throw EmulatorError("“\(trimmed)”: use expect hands <hour degrees> <minute degrees>")
                }
                return .expectHands(h, m)
            case "open": return .expectOpen(true)
            case "closed": return .expectOpen(false)
            case "opened": return .expectOpened(try arg(1))
            case "value":
                let p = try arg(1).split(separator: "=", maxSplits: 1)
                guard p.count == 2 else { throw EmulatorError("“\(trimmed)”: use expect value path=json") }
                return .expectValue(path: String(p[0]), json: String(p[1]))
            default: throw EmulatorError("“\(trimmed)”: unknown expectation")
            }
        default: throw EmulatorError("unknown step “\(trimmed)”")
        }
    }

    /// Splits on spaces, keeping "quoted strings" together. A token that *starts* with a quote loses its
    /// quotes (`"Counter 1"` → Counter 1); quotes inside a token stay (`zones=[["Home",-480]]`, `x="a b"`).
    /// Inside a stripped quoted token, `\"` is a literal quote.
    static func tokenize(_ s: String) -> [String] {
        var out: [String] = [], cur = "", quoted = false, strip = false, escaped = false
        for c in s {
            if escaped { cur.append(c); escaped = false; continue }
            if c == "\\" && quoted && strip { escaped = true; continue }
            if c == "\"" {
                if !quoted && cur.isEmpty { quoted = true; strip = true; continue }
                if quoted && strip { quoted = false; continue }
                quoted.toggle(); cur.append(c); continue
            }
            if c == " " && !quoted {
                if !cur.isEmpty { out.append(cur); cur = "" }
                strip = false
            } else { cur.append(c) }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    static func duration(_ s: String) throws -> Int {
        let units: [(String, Double)] = [("ms", 1), ("s", 1000), ("m", 60_000), ("h", 3_600_000)]
        for (u, f) in units where s.hasSuffix(u) {
            if let v = Double(s.dropLast(u.count)) { return Int(v * f) }
        }
        if let v = Int(s) { return v }
        throw EmulatorError("bad duration “\(s)” (use 500ms, 2s, 1m)")
    }

    /// Parses a whole script: steps separated by newlines or `;`. Returns steps and an optional start date.
    public static func parseScript(_ text: String) throws -> (steps: [EmulatorStep], start: Date?) {
        var start: Date?
        var steps: [EmulatorStep] = []
        let lines = text.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
        for raw in lines.flatMap({ splitSteps(String($0)) }) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("@"), !line.hasPrefix("@start ") { throw EmulatorError("unknown directive “\(line)” (only @start)") }
            if line.hasPrefix("@start ") {
                // "@start 2026-12-14 07:00" is local time; a trailing Z means UTC (machine-independent tests).
                var value = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"
                if value.hasSuffix("Z") { value.removeLast(); f.timeZone = TimeZone(identifier: "UTC") }
                start = f.date(from: value)
                if start == nil { throw EmulatorError("“\(line)”: use @start yyyy-MM-dd HH:mm (append Z for UTC)") }
                continue
            }
            if let s = try parse(line) { steps.append(s) }
        }
        return (steps, start)
    }

    /// Splits on `;` outside double quotes, so `expect text "a; b"` stays one step.
    static func splitSteps(_ line: String) -> [String] {
        var out: [String] = [], cur = "", quoted = false, previous: Character = " "
        for c in line {
            if c == "\"" && previous != "\\" { quoted.toggle() }
            previous = c
            if c == ";" && !quoted { out.append(cur); cur = "" } else { cur.append(c) }
        }
        out.append(cur)
        return out
    }
}

public extension AppEmulator {
    /// Runs steps; returns failures (empty = pass). Snapshots are written relative to `snapshotDirectory`.
    func run(_ steps: [EmulatorStep], snapshotDirectory: URL? = nil) -> [String] {
        var failures: [String] = []
        var requestMark = requests.count
        let errorMark = errors.count
        for step in steps {
            switch step {
            case .open: open()
            case .close: close()
            case .press(let b, let hold): press(b, hold: hold)
            case .event(let t): send(t)
            case .wait(let ms): advance(ms: ms)
            case .config(let kv): pushConfig(kv.mapValues(Self.jsonValue))
            case .set(let kv):
                for (k, v) in kv { common[k] = Self.jsonValue(v) }
                send("common_update") // GB's face reacts to common_update (e.g. device_offwrist)
            case .snapshot(let name):
                guard let frame, let dir = snapshotDirectory else { failures.append("snapshot \(name): nothing drawn yet"); continue }
                try? frame.png().write(to: dir.appendingPathComponent(name))
            case .expectText(let t, let present):
                let texts = frame?.texts ?? []
                if texts.contains(where: { $0.contains(t) }) != present {
                    failures.append("expected \(present ? "" : "no ")text “\(t)” on screen; screen shows \(texts.map { "“\($0)”" }.joined(separator: " ").ifEmpty("nothing"))")
                }
            case .expectImage(let name, let present):
                let images = frame?.images ?? []
                if images.contains(name) != present {
                    failures.append("expected \(present ? "" : "no ")icon “\(name)” on screen; screen shows \(images.joined(separator: ", ").ifEmpty("no icons"))")
                }
            case .expectRequest(let type):
                let recent = requests[requestMark...]
                if !recent.contains(where: { type == nil || $0.type == type }) {
                    failures.append("expected a req_data\(type.map { " of type \($0)" } ?? "") since the last check; got \(recent.map(\.raw).joined(separator: ", ").ifEmpty("none"))")
                }
                requestMark = requests.count
            case .expectNoRequest:
                if requests.count > requestMark { failures.append("expected no req_data; got \(requests[requestMark...].map(\.raw).joined(separator: ", "))") }
                requestMark = requests.count
            case .expectHands(let h, let m):
                func close(_ a: Double, _ b: Double) -> Bool { // equal within 1.5°, modulo full turns
                    let d = abs((a - b).truncatingRemainder(dividingBy: 360))
                    return min(d, 360 - d) < 1.5
                }
                if !close(hands.hour, h) || !close(hands.minute, m) {
                    failures.append(String(format: "expected hands %.0f° %.0f°, they're at %.0f° %.0f°", h, m, hands.hour, hands.minute))
                }
            case .expectValue(let path, let json):
                let actual = value(path)
                let a = actual.map(Self.compact) ?? "undefined"
                let e = Self.compact(Self.jsonValue(json))
                if a != e { failures.append("expected \(path) = \(e), it's \(a)") }
            case .expectOpen(let open):
                if isOpen != open { failures.append("expected the app to be \(open ? "open" : "closed")") }
            case .expectOpened(let name):
                if !openedApps.contains(name) {
                    failures.append("expected the app to open \(name); it opened \(openedApps.isEmpty ? "nothing" : openedApps.joined(separator: ", "))")
                }
            }
        }
        failures += errors.dropFirst(errorMark).map { "JavaScript error: \($0.text)" }
        return failures
    }

    /// "5" → 5, "true" → true, "\"x\"" → "x", anything else → the string.
    static func jsonValue(_ s: String) -> Any {
        (try? JSONSerialization.jsonObject(with: Data(s.utf8), options: .fragmentsAllowed)) ?? s
    }
}

extension String {
    func ifEmpty(_ other: String) -> String { isEmpty ? other : self }
}
