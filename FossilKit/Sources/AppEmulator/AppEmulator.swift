import Foundation
import JavaScriptCore
import CoreGraphics
import FossilKit

/// Runs a Hybrid HR app's `app.js` on the Mac: a firmware model (`FirmwareRuntime`), a virtual clock,
/// button events, timers, and a renderer for its layouts. Fast to iterate with and scriptable for tests.
///
/// It runs the JavaScript *source* in JavaScriptCore, not the JerryScript snapshot, so it can't catch
/// ES2015 syntax (JSC accepts it, the watch doesn't): `hrtool check`/`build` compile with jerry-snapshot for that.
public final class AppEmulator {
    public enum Button: String, CaseIterable, Sendable { case top, middle, bottom }

    public struct Entry: Sendable, CustomStringConvertible {
        public enum Kind: String, Sendable { case event, draw, hands, request, timer, state, note, console, error, notify, exit }
        public let ms: Int
        public let kind: Kind
        public let text: String
        public var description: String { String(format: "%7.2fs  %-7@ %@", Double(ms) / 1000, kind.rawValue as NSString, text) }
    }

    public struct Request {
        public let raw: String
        /// The query parsed as `{<query>}` (apps send JSON fragments such as `"type": "log", "data": …`).
        public let json: [String: Any]?
        public var type: String? { json?["type"] as? String }
    }

    public let project: AppProject
    public private(set) var entries: [Entry] = []
    public private(set) var frame: RenderedFrame?
    public private(set) var hands: (hour: Double, minute: Double) = (0, 0)
    public private(set) var requests: [Request] = []
    /// Apps this one opened with response.action {type: 'open_app', node_name} (watchfaces opening button apps).
    public private(set) var openedApps: [String] = []
    public private(set) var isOpen = false
    public private(set) var clockMs = 0
    public var errors: [Entry] { entries.filter { $0.kind == .error } }
    /// Values for the firmware's global `common` object (SDK "get_common()"), on top of the clock fields.
    public var common: [String: Any] = ["battery_soc": 80, "hr_bpm": 68, "step_count": 4200, "daily_goal": 10000,
                                        "calories": 350, "active_minutes": 20, "unit_setting": 0, "bluetooth_status": 1,
                                        "app_status": "connected"] // GB face: is_connected() reads app_status
    /// Called for every new entry (live output).
    public var onEntry: ((Entry) -> Void)?

    private let context: JSContext
    private var app: JSValue!
    private let startDate: Date
    private var timers: [String: Int] = [:]
    private let persistenceURL: URL?
    private let renderer: LayoutRenderer
    private var reported: Set<String> = []

    public init(project: AppProject, startDate: Date = Date(), persistence: URL? = nil) throws {
        self.project = project
        self.startDate = startDate
        self.persistenceURL = persistence
        renderer = LayoutRenderer(project: project)
        context = JSContext()!
        context.exceptionHandler = { [weak self] _, exception in
            let line = exception?.objectForKeyedSubscript("line")?.toString() ?? "?"
            self?.add(.error, "app.js:\(line): \(exception?.toString() ?? "unknown error")")
        }
        installNatives()
        context.evaluateScript(FirmwareRuntime.script, withSourceURL: URL(string: "firmware.js"))
        // jerry-snapshot compiles app.js as a function body (`generate -f ''`), so `return {…}` is the app.
        let value = context.evaluateScript("(function(){" + project.source + "\n})()", withSourceURL: URL(string: "app.js"))
        guard let value, value.isObject else {
            throw EmulatorError("app.js didn't return an app object\(errors.last.map { ": \($0.text)" } ?? "")")
        }
        app = value
        app.setValue(project.identifier, forProperty: "node_name")
        app.setValue(project.identifier, forProperty: "package_name")
        restorePersisted()
    }

    // MARK: Driving the app

    /// Launches the app as the launcher would: init(), then system_state_update → visible.
    public func open() {
        guard !isOpen else { return }
        isOpen = true
        add(.state, "app opened")
        if app.hasProperty("init") { call("init", []) }
        dispatch(["type": "system_state_update", "de": true, "ze": "background", "le": "visible"])
    }

    public func close() {
        guard isOpen else { return }
        dispatch(["type": "system_state_update", "de": true, "ze": "visible", "le": "background"])
        isOpen = false
        add(.state, "app closed")
    }

    /// Short press: `<pos>_press` then `<pos>_short_press_release`. Hold: `_press`, `_hold`, `_long_press_release`.
    public func press(_ button: Button, hold: Bool = false) {
        let p = button.rawValue
        let events = hold ? ["\(p)_press", "\(p)_hold", "\(p)_long_press_release"] : ["\(p)_press", "\(p)_short_press_release"]
        for e in events where isOpen { dispatch(["type": e]) }
    }

    /// Any event by its type name (flick_away, double_tap, …) plus extra fields.
    public func send(_ type: String, _ fields: [String: Any] = [:]) {
        dispatch(fields.merging(["type": type]) { a, _ in a })
    }

    /// Advances the virtual clock, firing timers in order.
    public func advance(ms: Int) {
        let target = clockMs + max(0, ms)
        while let next = timers.min(by: { $0.value < $1.value }), next.value <= target {
            timers[next.key] = nil
            clockMs = max(clockMs, next.value)
            if next.key == Self.timeTellingTimer {
                // Watchfaces: the firmware asks for new hand positions every 20 s (GB face comment).
                timers[next.key] = clockMs + 20_000
                dispatch(["type": "time_telling_update"])
                continue
            }
            add(.timer, "\(next.key) expired")
            dispatch(["type": "timer_expired", "timer_name": next.key])
        }
        clockMs = target
    }

    /// What the phone sends with `{"push":{"set":{"<app>._.config.<key>": value}}}`. Modelled as setting
    /// `app.config[key]` and sending `node_config_update` (the firmware's exact behaviour is undocumented).
    public func pushConfig(_ values: [String: Any]) {
        let config = app.objectForKeyedSubscript("config").isObject ? app.objectForKeyedSubscript("config")! : JSValue(newObjectIn: context)!
        for (k, v) in values { config.setValue(v, forProperty: k) }
        app.setValue(config, forProperty: "config")
        add(.event, "config push \(Self.compact(values))")
        dispatch(["type": "node_config_update"])
    }

    /// Reads a property of the app object (for tests: `self.count`).
    public func value(_ path: String) -> Any? {
        var v: JSValue? = app
        for key in path.split(separator: ".") { v = v?.objectForKeyedSubscript(String(key)) }
        guard let v, !v.isUndefined else { return nil }
        return v.toObject()
    }

    // MARK: Dispatch

    private func dispatch(_ event: [String: Any]) {
        guard isOpen || event["type"] as? String == "system_state_update" else { return }
        updateCommon()
        let type = event["type"] as? String ?? "?"
        if type != "timer_expired" { add(.event, type) }
        let response = JSValue(newObjectIn: context)!
        call("handler", [JSValue(object: event, in: context)!, response])
        apply(response)
    }

    private func call(_ method: String, _ args: [Any]) {
        guard app.hasProperty(method) else { add(.error, "app has no \(method)()"); return }
        _ = app.invokeMethod(method, withArguments: args)
    }

    /// Acts on what the app put in `response` (SDK: draw, move, i, action).
    private func apply(_ response: JSValue) {
        if let move = response.objectForKeyedSubscript("move"), move.isObject {
            let h = move.objectForKeyedSubscript("h").toDouble(), m = move.objectForKeyedSubscript("m").toDouble()
            hands = move.objectForKeyedSubscript("is_relative").toBool() ? (hands.hour + h, hands.minute + m) : (h, m)
            add(.hands, String(format: "hour %.0f°  minute %.0f°", hands.hour, hands.minute))
        }
        if let draw = response.objectForKeyedSubscript("draw"), draw.isObject,
           let dict = draw.toDictionary() as? [String: Any] {
            for (_, value) in dict {
                guard let node = value as? [String: Any], let info = node["layout_info"] as? [String: Any] else { continue }
                let rendered = renderer.render(info: info, hands: hands)
                frame = rendered
                let file = info["json_file"] as? String ?? "?"
                add(.draw, "\(file): " + (rendered.texts.isEmpty ? "(no text)" : rendered.texts.map { "“\($0)”" }.joined(separator: " ")))
                for w in rendered.warnings where reported.insert(w).inserted { add(.note, w) }
            }
        }
        if let events = response.objectForKeyedSubscript("i"), events.isArray, let list = events.toArray() as? [[String: Any]] {
            for e in list {
                if e["type"] as? String == "urgent_notification", let info = e["info"] as? [String: Any] {
                    add(.notify, "notification “\(info["title"] ?? "")”")
                } else {
                    add(.note, "generic event \(e["type"] ?? "?")")
                }
            }
        }
        // SDK examples leave with {type: 'go_back' | 'go_home', Se: kill_app}. The app is then told it left the
        // screen (system_state_update → background, as when closed from the launcher), so it can stop timers.
        if let action = response.objectForKeyedSubscript("action"), action.isObject {
            let kill = action.objectForKeyedSubscript("Se").toBool()
            switch action.objectForKeyedSubscript("type").toString() {
            case let type? where type == "go_home" || type == "go_back":
                add(.exit, "\(type): back to the \(type == "go_home" ? "watchface" : "launcher")\(kill ? "" : " (app keeps running)")")
                close()
            case "open_app"?:
                let name = action.objectForKeyedSubscript("node_name").toString() ?? ""
                openedApps.append(name)
                add(.note, "opened \(name)")
            case let other?: add(.note, "action \(other) isn't modelled by the emulator")
            case nil: break
            }
        }
    }

    // MARK: Natives

    private func installNatives() {
        let hr = JSValue(newObjectIn: context)!
        func fn(_ name: String, _ block: Any) { hr.setValue(block, forProperty: name) }
        fn("request", { [unowned self] (node: String, query: String, timeout: Int) in
            let json = (try? JSONSerialization.jsonObject(with: Data("{\(query)}".utf8))) as? [String: Any]
            requests.append(Request(raw: query, json: json))
            add(.request, "req_data {\(query)}" + (json == nil ? "  ⚠︎ not valid JSON once wrapped in {}" : ""))
        } as @convention(block) (String, String, Int) -> Void)
        fn("startTimer", { [unowned self] (name: String, ms: Int) in
            timers[name] = clockMs + ms
            add(.timer, "start \(name) (\(ms) ms)")
        } as @convention(block) (String, Int) -> Void)
        fn("stopTimer", { [unowned self] (name: String) in timers[name] = nil } as @convention(block) (String) -> Void)
        fn("now", { [unowned self] in clockMs } as @convention(block) () -> Int)
        fn("unixTime", { [unowned self] in Int(currentDate.timeIntervalSince1970) } as @convention(block) () -> Int)
        fn("persist", { [unowned self] in savePersisted() } as @convention(block) () -> Void)
        fn("note", { [unowned self] (s: String) in add(.note, s) } as @convention(block) (String) -> Void)
        fn("timeTelling", { [unowned self] (on: Bool) -> [String: Double] in
            add(.note, on ? "enable_time_telling()" : "disable_time_telling()")
            timers[Self.timeTellingTimer] = on ? clockMs + 20_000 : nil
            let c = Calendar.current.dateComponents([.hour, .minute], from: currentDate)
            let h = Double(c.hour ?? 0), m = Double(c.minute ?? 0)
            return ["hour_pos": (h.truncatingRemainder(dividingBy: 12)) * 30 + m / 2, "minute_pos": m * 6]
        } as @convention(block) (Bool) -> [String: Double])
        fn("consoleLog", { [unowned self] (s: String) in add(.console, s + "   (console.log isn't available on the watch)") } as @convention(block) (String) -> Void)
        fn("stateChanged", { [unowned self] (from: String, to: String) in add(.state, "\(from) → \(to)") } as @convention(block) (String, String) -> Void)
        context.setObject(hr, forKeyedSubscript: "__hr" as NSString)
        context.setObject(JSValue(newObjectIn: context), forKeyedSubscript: "common" as NSString)
    }

    private static let timeTellingTimer = "__time_telling"

    public var currentDate: Date { startDate.addingTimeInterval(Double(clockMs) / 1000) }

    private func updateCommon() {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: currentDate)
        let common = context.objectForKeyedSubscript("common")!
        let clock: [String: Any] = ["hour": c.hour ?? 0, "minute": c.minute ?? 0, "date": c.day ?? 1, "day": (c.weekday ?? 1) - 1,
                                    "month": c.month ?? 1, "year": c.year ?? 2026,
                                    "time_zone_local": TimeZone.current.secondsFromGMT(for: currentDate) / 60]
        for (k, v) in clock.merging(self.common, uniquingKeysWith: { _, b in b }) { common.setValue(v, forProperty: k) }
    }

    // MARK: Persistence (SDK save_node_persist: the fields named in persist.data)

    private func savePersisted() {
        let names = app.objectForKeyedSubscript("persist")?.objectForKeyedSubscript("data")?.toArray() as? [String] ?? []
        var values: [String: Any] = [:]
        for n in names { if let v = app.objectForKeyedSubscript(n), !v.isUndefined { values[n] = v.toObject() } }
        add(.note, "save_node_persist: \(names.joined(separator: ", "))")
        if let url = persistenceURL, let data = try? JSONSerialization.data(withJSONObject: values) { try? data.write(to: url) }
    }

    private func restorePersisted() {
        guard let url = persistenceURL, let data = try? Data(contentsOf: url),
              let values = try? JSONSerialization.jsonObject(with: data) as? [String: Any], !values.isEmpty else { return }
        for (k, v) in values { app.setValue(v, forProperty: k) }
        add(.note, "restored persisted \(values.keys.sorted().joined(separator: ", "))")
    }

    private func add(_ kind: Entry.Kind, _ text: String) {
        let e = Entry(ms: clockMs, kind: kind, text: text)
        entries.append(e)
        onEntry?(e)
    }

    static func compact(_ v: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys, .fragmentsAllowed])).map { String(decoding: $0, as: UTF8.self) } ?? "\(v)"
    }
}

public struct EmulatorError: LocalizedError, CustomStringConvertible {
    public let description: String
    public init(_ d: String) { description = d }
    public var errorDescription: String? { description }
}
