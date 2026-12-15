import Foundation
import FossilKit

/// Static checks for an app project — the mistakes that otherwise only show up as a blank screen or a
/// silent install failure on the watch. Rules come from the Fossil-HR-SDK (README, DOCUMENTATION.md,
/// examples) and from what `WappFile`/`hrtool inspect` validate.
public enum AppLinter {
    public struct Finding: CustomStringConvertible {
        public enum Level: String { case error, warning, info }
        public let level: Level
        public let message: String
        public init(level: Level, message: String) { self.level = level; self.message = message }
        public var description: String { "\(level == .error ? "✘" : level == .warning ? "⚠︎" : "ℹ︎") \(message)" }
    }

    /// `syntaxHints`: regex-based ES2015 hints. Pass false once jerry-snapshot has compiled the file:
    /// the compiler is authoritative and the hints can misfire (e.g. on a regex literal containing a quote).
    public static func check(_ p: AppProject, syntaxHints: Bool = true) -> [Finding] {
        var out: [Finding] = []
        func error(_ m: String) { out.append(.init(level: .error, message: m)) }
        func warn(_ m: String) { out.append(.init(level: .warning, message: m)) }
        func info(_ m: String) { out.append(.init(level: .info, message: m)) }

        // Identity
        if p.identifier.range(of: "^[A-Za-z][A-Za-z0-9_]*$", options: .regularExpression) == nil {
            error("identifier “\(p.identifier)” should be letters and digits only")
        }
        if p.isWatchface {
            if p.identifier.hasSuffix("App") { warn("watchface identifier “\(p.identifier)” ends in “App”; the phone app lists it as an app") }
        } else if !p.identifier.hasSuffix("App") {
            warn("identifier “\(p.identifier)” doesn't end in “App”; the phone app lists it as a watchface (stock apps are timerApp, weatherApp…)")
        }
        if p.displayName?.isEmpty ?? true { warn("no build/files/display_name/display_name — the launcher shows an empty name") }
        if p.identifier.count > 31 { warn("identifier is long (\(p.identifier.count) chars); stock names are short") }

        // ES5 only: JerryScript 2.1 (SDK README). jerry-snapshot catches all of this; these hints are cheaper.
        let es2015: [(String, String)] = [("\\b(let|const)\\s", "let/const"), ("=>", "arrow functions"), ("`", "template literals"),
                                          ("\\bclass\\s+[A-Z]", "classes"), ("\\.\\.\\.[A-Za-z_]", "spread"), ("\\bfor\\s*\\([^)]*\\bof\\b", "for…of")]
        for (pattern, name) in es2015 where syntaxHints {
            if let line = firstLine(matching: pattern, in: stripComments(p.source)) {
                error("app.js:\(line) uses \(name) — the watch runs ES5 (JerryScript 2.1)")
            }
        }
        // A regex literal compiled and ran in the emulator but the watch wouldn't start the app at all
        // (fell back to the default face, 2026-12-14): its JerryScript appears to be built without RegExp.
        if let line = firstLine(matching: #"(^|[=(,:!&|?{};]|return)\s*/[^/*\s][^/\n]*/[gimuy]*\s*[,);.]"#, in: p.source) { // not stripComments: a quote inside the regex derails it
            error("app.js line \(line): regular expression — the watch wouldn't start an app containing one. Use split/indexOf instead")
        }
        if p.source.contains("console.log") { warn("app.js uses console.log, which the watch doesn't have; use req_data (see the template's log())") }
        if !p.source.contains("handler") { error("app.js has no handler — the firmware delivers every event to app.handler(event, response)") }

        // Layouts referenced from code exist and parse.
        let referenced = Set(matches(#"json_file\s*:\s*['"]([^'"]+)['"]"#, in: p.source))
        // `json_file: 'face_' + n` picks one of several layouts: the literal is a prefix.
        let prefixes = Set(matches(#"json_file\s*:\s*['"]([^'"]+)['"]\s*\+"#, in: p.source))
        for name in referenced.sorted() where p.layoutFiles[name] == nil {
            if prefixes.contains(name) {
                if !p.layoutFiles.keys.contains(where: { $0.hasPrefix(name) }) { error("app.js draws layouts “\(name)…” but none exist in build/files/layout") }
                continue
            }
            error("app.js draws layout “\(name)” but build/files/layout/\(name) doesn't exist")
        }
        var images = Set<String>()
        for (name, data) in p.layoutFiles.sorted(by: { $0.key < $1.key }) {
            guard let nodes = p.layout(named: name) else {
                error("layout “\(name)” isn't valid JSON (\(String(data: data.prefix(40), encoding: .utf8) ?? "binary")…)")
                continue
            }
            let ids = Set(nodes.compactMap { ($0["id"] as? NSNumber)?.intValue })
            if ids.count != nodes.count { error("layout “\(name)”: every node needs a unique numeric id") }
            // On hardware (fw VA0.0.3.0r.v21, 2026-12-14) layouts using ids 39 and up drew nothing at all, and the
            // same layouts numbered 0…n-1 drew fine. Ids up to 38, with gaps, also worked; contiguous is safest.
            if let top = ids.max(), top >= 39 {
                error("layout “\(name)”: node id \(top) — the watch drew nothing for layouts with ids of 39 or more. Number nodes 0, 1, 2…")
            } else if let top = ids.max(), top >= nodes.count {
                info("layout “\(name)”: ids aren't 0…\(nodes.count - 1); that's worked, but contiguous ids are what's proven")
            }
            for n in nodes {
                if let pid = (n["parent_id"] as? NSNumber)?.intValue, !ids.contains(pid) {
                    error("layout “\(name)”: node \(n["id"] ?? "?") has parent_id \(pid), which doesn't exist")
                }
                if n["type"] == nil { error("layout “\(name)”: node \(n["id"] ?? "?") has no type") }
                // On a real watch (fw VA0.0.3.0r.v21) a 240-wide absolute text node drew clipped off the left
                // edge. Gadgetbridge's apps (fossil-hr-gbapps) never size text; they use relative placement.
                if n["type"] as? String == "text", (n["placement"] as? [String: Any])?["type"] as? String != "relative" {
                    warn("layout “\(name)”: text node \(n["id"] ?? "?") is placed absolutely; on the watch that drew off-screen. Put it in a container (cross_alignment 1 centers) with \"placement\": {\"type\": \"relative\"} and no dimension")
                }
                // On a real watch (fw VA0.0.3.0r.v21, black face) a text node without a color didn't show at
                // all and one with color 2 was barely visible; color 3 is white. text_page defaults to white.
                if n["type"] as? String == "text" {
                    let c = (n["color"] as? NSNumber)?.intValue
                    if c == nil { warn("layout “\(name)”: text node \(n["id"] ?? "?") has no color; on the watch that's black, invisible on a dark face. Use \"color\": 3 for white") }
                    else if c == 2 { warn("layout “\(name)”: text node \(n["id"] ?? "?") uses color 2, which was barely visible on a real watch. Use 3 unless you want it faint") }
                }
                for key in ["header_icon", "title_icon", "image_name"] {
                    if let img = n[key] as? String, !img.isEmpty, !img.hasPrefix("#") { images.insert(img) }
                }
            }
            if !referenced.contains(name), !p.source.contains(name), !prefixes.contains(where: { name.hasPrefix($0) }) { warn("layout “\(name)” isn't used by app.js") }
            let placeholders = Set(matches(##""#([A-Za-z0-9_]+)""##, in: String(decoding: data, as: UTF8.self)))
            if !placeholders.isEmpty { info("layout “\(name)” expects: \(placeholders.sorted().joined(separator: ", "))") }
        }
        // Not an error: the SDK's simple-menu uses icStopwatch without shipping it, so the firmware
        // appears to have built-in icons for stock names.
        for img in images.sorted() where p.iconFiles[img] == nil {
            warn("a layout uses image “\(img)”, which isn't in build/files/icons (fine only if the watch has a built-in icon by that name)")
        }

        // Icons: the SDK's sizes (CUSTOM_APPS.md "Icon rules").
        let expected: [String: Int] = ["!icon_lg": 44, "!icon_sm": 44, "icHome": 14]
        for (name, size) in expected.sorted(by: { $0.key < $1.key }) {
            guard let data = p.iconFiles[name] else {
                if name != "icHome" || images.contains("icHome") { warn("no icons/\(name) — the launcher shows a blank icon") }
                continue
            }
            if let img = GrayImage.decodeRLE(data), img.width != size || img.height != size {
                warn("icons/\(name) is \(img.width)×\(img.height); the watch expects \(size)×\(size)")
            }
        }
        for (name, data) in p.iconFiles where GrayImage.decodeRLE(data) == nil && name != "background.raw" {
            error("icons/\(name) isn't an RLE icon — convert PNGs with `hrtool icon in.png out`")
        }

        // Timers must be declared in manifest.timers (SDK: "id (one of the strings declared in the manifest)").
        let declared = Set(matches(#"timers\s*:\s*\[([^\]]*)\]"#, in: p.source).flatMap { matches(#"['"]([^'"]+)['"]"#, in: $0) })
        for t in Set(matches(#"start_timer\([^,]+,\s*['"]([^'"]+)['"]"#, in: p.source)).sorted() where !declared.contains(t) {
            error("start_timer uses “\(t)”, which isn't in manifest.timers")
        }
        return out
    }

    // MARK: helpers

    static func matches(_ pattern: String, in text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            $0.numberOfRanges > 1 ? Range($0.range(at: 1), in: text).map { String(text[$0]) } : nil
        }
    }

    static func firstLine(matching pattern: String, in text: String) -> Int? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range, in: text) else { return nil }
        return text[..<r.lowerBound].filter { $0 == "\n" }.count + 1
    }

    /// Blanks out comments and string contents (keeping newlines) so syntax hints don't fire on them.
    static func stripComments(_ s: String) -> String {
        var out = "", i = s.startIndex
        var inLine = false, inBlock = false, quote: Character?
        while i < s.endIndex {
            let c = s[i], next = s.index(after: i) < s.endIndex ? s[s.index(after: i)] : nil
            if inLine { if c == "\n" { inLine = false; out.append(c) } }
            else if inBlock { if c == "*" && next == "/" { inBlock = false; i = s.index(after: i) } else if c == "\n" { out.append(c) } }
            else if let q = quote { if c == "\\" { i = s.index(after: i) } else if c == q { quote = nil; out.append(c) } else if c == "\n" { out.append(c) } }
            else if c == "/" && next == "/" { inLine = true }
            else if c == "/" && next == "*" { inBlock = true; i = s.index(after: i) }
            else if c == "'" || c == "\"" { quote = c; out.append(c) }
            else { out.append(c) }
            if i < s.endIndex { i = s.index(after: i) }
        }
        return out
    }
}
