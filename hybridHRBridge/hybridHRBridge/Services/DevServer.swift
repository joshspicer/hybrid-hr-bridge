import Foundation
import Network
import FossilKit

/// Tiny HTTP server for the inner dev loop: `hrtool install app.wapp --phone http://<ip>:8080 --token <t>`.
/// Off by default; every request needs `Authorization: Bearer <token>` (or `?token=`).
///
///   GET  /status                    watch + connection summary (JSON)
///   GET  /config                    every item of the watch's configuration file, read-only (text)
///   GET  /apps                      installed apps (JSON)
///   POST /install                   body = .wapp → installs it
///   POST /json                      body = JSON → raw put to the watch (e.g. push config to your app)
///   POST /notify                    body = {"sender": "...", "message": "...", "app": "generic"}
///   POST /notify/clear              dismisses the notifications this app sent (like the button in Settings)
///   POST /activate?name=X  /start?name=X  /uninstall?name=X
///   GET  /download?handle=0x0B00    raw file from the watch
///   GET  /logs?lines=500            recent records (filters below; `format=jsonl` for structured)
///   GET  /logs/stream               live records until the client disconnects (`hrtool logs -f`)
///   GET  /diagnostics               zip bundle: session logs, crash reports, raw activity, summary
///   POST /mark                      body = note → marker in the log timeline
///   GET  /alarms                    alarm list (JSON);  PUT /alarms  body = JSON list → replace + sync
///   POST /alarms/add?time=07:30&days=2,3,4&title=Gym    POST /alarms/set?id=<uuid|time>&on=0|1
///
/// Log filters: `level=trace|debug|info|warning|error`, `packets=1`, `cat=BLE,Request`, `grep=text`,
/// `since=<seq>`, `format=text|jsonl`.
@MainActor
final class DevServer: ModelLinked {
    weak var model: AppModel?
    private(set) var isRunning = false
    private(set) var port: UInt16 = 0
    private var listener: NWListener?
    /// The port `start` asked for; nil after `stop`, so a pending EADDRINUSE retry gives up.
    private var wantedPort: UInt16?
    private var token = ""
    private let queue = DispatchQueue(label: "DevServer")
    nonisolated private static let maxBody = 4 * 1024 * 1024

    /// Idempotent: settings are re-applied on every settings change, so an already-listening server
    /// only picks up the new token. Rebinding at once would fail with EADDRINUSE, because
    /// `NWListener.cancel()` releases the port asynchronously.
    func start(port: UInt16, token: String) {
        self.token = token
        if listener != nil, self.port == port { return }
        stop()
        wantedPort = port
        bind(port: port, attempt: 1)
    }

    private func bind(port: UInt16, attempt: Int) {
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
            l.newConnectionHandler = { [weak self] conn in
                Task { @MainActor [weak self] in self?.accept(conn) }
            }
            l.stateUpdateHandler = { [weak self, weak l] state in
                Task { @MainActor [weak self] in
                    switch state {
                    case .ready: log.info("DevServer", "listening on \(DevServer.localAddress() ?? "?"):\(port)")
                    case .failed(let e):
                        guard let self, let l, self.listener === l else { return }
                        self.listener = nil
                        self.isRunning = false
                        if case .posix(.EADDRINUSE) = e, attempt < 5 {
                            log.info("DevServer", "port \(port) still in use — retrying (\(attempt))")
                            try? await Task.sleep(for: .seconds(1))
                            if self.listener == nil, self.wantedPort == port { self.bind(port: port, attempt: attempt + 1) }
                        } else {
                            log.error("DevServer", "failed: \(e)")
                        }
                    default: break
                    }
                }
            }
            l.start(queue: queue)
            listener = l
            isRunning = true
            self.port = port
        } catch {
            log.error("DevServer", "could not start: \(error.localizedDescription)")
        }
    }

    /// After the app comes back to the front. A suspended app's listening socket can be dead without
    /// the listener ever reporting it (2026-12-14: nothing answered on the port after a trip to the
    /// background), so bind afresh rather than trust the old one.
    func restart() {
        guard listener != nil || wantedPort != nil else { return }
        let port = wantedPort ?? self.port
        stop()
        wantedPort = port
        bind(port: port, attempt: 1) // EADDRINUSE while the old socket closes is retried above
    }

    func stop() {
        wantedPort = nil
        listener?.cancel()
        listener = nil
        isRunning = false
    }

    var url: String? { DevServer.localAddress().map { "http://\($0):\(port)" } }

    // MARK: Connection handling

    private func accept(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn, buffer: Data())
    }

    private nonisolated func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] chunk, _, done, error in
            guard let self else { return }
            var buf = buffer
            if let chunk { buf.append(chunk) }
            if let request = HTTPRequest(parsing: buf) {
                if request.path == "/logs/stream" {
                    Task { @MainActor in self.startStream(conn, request) }
                    return
                }
                Task { @MainActor in
                    let response = await self.route(request)
                    conn.send(content: response.encoded(), completion: .contentProcessed { _ in conn.cancel() })
                }
            } else if error != nil || done || buf.count > DevServer.maxBody {
                conn.cancel()
            } else {
                self.receive(conn, buffer: buf)
            }
        }
    }

    func authorized(_ req: HTTPRequest) -> Bool {
        guard !token.isEmpty, let given = req.bearer ?? req.query["token"] else { return false }
        // Constant-time compare, so response timing doesn't leak how much of the token matched.
        let a = Array(given.utf8), b = Array(token.utf8)
        return a.count == b.count && zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private func route(_ req: HTTPRequest) async -> HTTPResponse {
        guard authorized(req) else {
            return .text(401, "missing or wrong token (see Settings › Developer › Dev Server in the app)\n")
        }
        guard let model else { return .text(503, "app not ready\n") }
        if req.path != "/logs" { log.info("DevServer", "\(req.method) \(req.path) (\(req.body.count) bytes)") }
        do {
            switch (req.method, req.path) {
            case ("GET", "/status"): return .json(model.statusSummary)
            case ("GET", "/config"):
                guard let w = model.watch else { throw FossilError.notConnected }
                let lines = try await w.readConfiguration().items.map { item in
                    if case .unknown(let id, let content) = item { return String(format: "0x%04X unknown ", id) + content.hex }
                    return String(format: "0x%04X ", item.id) + String(describing: item)
                }
                return .text(200, lines.joined(separator: "\n") + "\n")
            case ("GET", "/apps"): return .json(["apps": model.apps.map { ["name": $0.name, "version": $0.version, "watchface": $0.isWatchface] }])
            case ("POST", "/install"): return .text(200, try await model.install(req.body) + "\n")
            case ("POST", "/json"):
                try await model.sendJSON(String(decoding: req.body, as: UTF8.self))
                return .text(200, "sent\n")
            case ("POST", "/notify"):
                let obj = (try? JSONSerialization.jsonObject(with: req.body) as? [String: String]) ?? [:]
                try await model.sendNotification(app: obj["app"] ?? "generic", sender: obj["sender"] ?? "hrtool", message: obj["message"] ?? "Hello from hrtool")
                return .text(200, "sent\n")
            case ("POST", "/notify/clear"):
                let count = model.sentNotificationIDs.count
                await model.clearSentNotifications()
                return .text(200, "cleared \(count - model.sentNotificationIDs.count) of \(count)\n")
            case ("POST", "/activate"), ("POST", "/start"), ("POST", "/uninstall"):
                guard let app = model.apps.first(where: { $0.name == req.query["name"] }) else { return .text(404, "no such app\n") }
                if req.path == "/activate" { await model.activate(app) }
                else if req.path == "/start" { await model.start(app) }
                else { await model.uninstall(app) }
                return .text(200, "ok\n")
            case ("GET", "/download"):
                guard let raw = req.query["handle"], let handle = UInt16(raw.replacingOccurrences(of: "0x", with: ""), radix: 16),
                      let url = await model.download(handle: handle) else { return .text(400, "pass ?handle=0xMMmm\n") }
                return HTTPResponse(status: 200, contentType: "application/octet-stream", body: (try? Data(contentsOf: url)) ?? Data())
            case ("GET", "/logs"):
                return recentLogs(req)
            case ("GET", "/diagnostics"):
                let url = try DiagnosticsBundle.make(model: model)
                return HTTPResponse(status: 200, contentType: "application/zip", body: try Data(contentsOf: url))
            case ("GET", "/alarms"), ("PUT", "/alarms"), ("POST", "/alarms/add"), ("POST", "/alarms/set"):
                return try await alarms(req, model)
            case ("POST", "/shortcut"):
                // Binds a button to a shortcut: ?slot=1…6 (top press, top hold, middle press, middle hold,
                // bottom press, bottom hold)&name=Lights. Without name, runs the slot's shortcut as a press would.
                guard let slot = req.query["slot"].flatMap(Int.init),
                      let p = ShortcutButtons.positions.first(where: { $0.slot == slot }) else { return .text(400, "pass ?slot=1…6\n") }
                guard let name = req.query["name"] else { return .text(200, await model.runShortcut(slot: slot) + "\n") }
                model.settings.buttonShortcuts["\(slot)"] = name
                await model.requestNotificationPermission() // as the Buttons screen does; needed for background presses
                model.settings.watch.buttons[keyPath: p.keyPath] = ShortcutButtons.appName(slot)
                return .text(200, "\(p.title) → “\(name)” (saving to the watch)\n")
            case ("POST", "/face"):
                await model.useAtAGlanceFace() // install if needed, make it the watchface, send its data
                return .text(200, model.faceInstalled ? "At a Glance is the watchface; icons \(model.faceIcons())\n" : "not installed\n")
            case ("POST", "/aviation"):
                // ?airport=KSEA&every=30&on=0|1 change settings; then fetches now and updates the face.
                if let id = req.query["airport"] { model.settings.aviation.airport = AviationWeather.normalized(id) ?? id }
                if let m = req.query["every"].flatMap(Int.init) { model.settings.aviation.refreshMinutes = m }
                if let on = req.query["on"] { model.settings.aviation.enabled = on != "0" }
                return .text(200, await model.refreshAviationWeather(force: true) + "\n")
            case ("POST", "/mark"):
                log.mark(String(decoding: req.body, as: UTF8.self))
                return .text(200, "marked\n")
            default:
                return .text(404, "unknown endpoint — try GET /status\n")
            }
        } catch {
            return .text(500, "error: \(error.localizedDescription)\n")
        }
    }

    /// IPv4 address of Wi-Fi (en0), for display.
    nonisolated static func localAddress() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = p.pointee
            guard ifa.ifa_addr.pointee.sa_family == UInt8(AF_INET), String(cString: ifa.ifa_name) == "en0" else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(ifa.ifa_addr, socklen_t(ifa.ifa_addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            return String(cString: host)
        }
        return nil
    }
}

struct HTTPRequest {
    var method = "", path = "", query: [String: String] = [:], headers: [String: String] = [:], body = Data()
    var bearer: String? { headers["authorization"].flatMap { $0.hasPrefix("Bearer ") ? String($0.dropFirst(7)) : nil } }

    /// Returns nil until the full request (headers + Content-Length body) has arrived.
    init?(parsing data: Data) {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let parts = head.first?.split(separator: " ") ?? []
        guard parts.count >= 2 else { return nil }
        method = String(parts[0])
        let target = URLComponents(string: String(parts[1]))
        path = target?.path ?? "/"
        for item in target?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        for line in head.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard let length = Int(headers["content-length"] ?? "0"), length >= 0 else { return nil } // closed as malformed
        let bodyStart = end.upperBound
        guard data.count - bodyStart >= length else { return nil }
        body = data.subdata(in: bodyStart..<(bodyStart + length))
    }
}

struct HTTPResponse {
    var status: Int
    var contentType: String
    var body: Data

    static func text(_ status: Int, _ s: String) -> HTTPResponse { .init(status: status, contentType: "text/plain; charset=utf-8", body: Data(s.utf8)) }
    static func json(_ obj: Any) -> HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
        return .init(status: 200, contentType: "application/json", body: data)
    }

    func encoded() -> Data {
        let reason = [200: "OK", 400: "Bad Request", 401: "Unauthorized", 404: "Not Found", 409: "Conflict", 500: "Internal Server Error", 503: "Service Unavailable"][status] ?? "OK"
        var d = Data("HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
        d.append(body)
        return d
    }
}
