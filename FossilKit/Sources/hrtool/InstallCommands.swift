import Foundation
import FossilKit
import FossilBLE
import FossilSimulator

enum InstallCommands {
    // MARK: Phone developer server (see the app's DevServer.swift for the API)

    struct Phone {
        let base: URL
        let token: String

        init(_ args: Args) throws {
            guard let raw = args.value("--phone", env: "HR_PHONE"), let u = URL(string: raw.hasPrefix("http") ? raw : "http://\(raw)") else {
                throw CLIError("pass --phone http://<iphone-ip>:8080 (shown in the app under Settings › Developer › Dev Server) or set HR_PHONE")
            }
            guard let t = args.value("--token", env: "HR_TOKEN") else { throw CLIError("pass --token (shown in the app) or set HR_TOKEN") }
            base = u; token = t
        }

        private func url(_ path: String, _ query: [URLQueryItem]) -> URL {
            var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
            if !query.isEmpty { c.queryItems = query }
            return c.url!
        }

        /// Long-lived GET whose body arrives line by line (`/logs/stream`).
        func stream(_ path: String, query: [URLQueryItem]) async throws -> URLSession.AsyncBytes {
            var req = URLRequest(url: url(path, query), timeoutInterval: 3600)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (bytes, response) = try await URLSession.shared.bytes(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 { throw CLIError("phone rejected the token (see Settings › Developer › Dev Server)") }
            guard status == 200 else { throw URLError(.badServerResponse) }
            return bytes
        }

        func send(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil,
                  contentType: String = "application/octet-stream", timeout: TimeInterval = 300) async throws -> Data {
            var req = URLRequest(url: url(path, query), timeoutInterval: timeout)
            req.httpMethod = method
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let body { req.httpBody = body; req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
            let (data, response) = try await URLSession.shared.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                throw CLIError("phone answered \(status): \(String(decoding: data, as: UTF8.self))")
            }
            return data
        }
    }

    static func install(_ args: Args) async throws {
        guard let path = args.positional.first else { throw CLIError("usage: hrtool install <file.wapp> (--phone URL --token T | --ble)") }
        let data = try Data(contentsOf: url(path))
        let wapp = try WappFile(data: data) // validate locally first
        if args.flags.contains("--ble") {
            let watch = try await connectBLE(args)
            print("uploading \(wapp.identifier) \(wapp.version) (\(data.count) bytes)…")
            try await watch.install(data)
            print("✓ installed. Apps on watch: \(await watch.installedApps.map(\.name).joined(separator: ", "))")
            await watch.disconnect()
        } else {
            let phone = try Phone(args)
            print("uploading \(wapp.identifier) \(wapp.version) (\(data.count) bytes) via \(phone.base.host ?? "phone")…")
            let reply = try await phone.send("POST", "install", body: data)
            print("✓ \(String(decoding: reply, as: UTF8.self))")
        }
    }

    static func json(_ args: Args) async throws {
        guard let text = args.positional.first else { throw CLIError("usage: hrtool json '<json>' --phone … --token …") }
        guard (try? JSONSerialization.jsonObject(with: Data(text.utf8))) != nil else { throw CLIError("not valid JSON") }
        if args.flags.contains("--ble") {
            let watch = try await connectBLE(args)
            try await watch.sendJSON(string: text)
            await watch.disconnect()
        } else {
            _ = try await Phone(args).send("POST", "json", body: Data(text.utf8), contentType: "application/json")
        }
        print("✓ sent")
    }

    static func status(_ args: Args) async throws {
        let data = try await Phone(args).send("GET", "status")
        if let obj = try? JSONSerialization.jsonObject(with: data),
           let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
            print(String(decoding: pretty, as: UTF8.self))
        } else {
            print(String(decoding: data, as: UTF8.self))
        }
    }

    // MARK: Direct Bluetooth from the Mac

    static func scan(_ args: Args) async throws {
        let central = BLECentral()
        print("scanning for 10 s…")
        let stream = try await central.scan()
        Task { try? await Task.sleep(nanoseconds: 10_000_000_000); central.stopScan() }
        var seen = Set<UUID>()
        for await w in stream where seen.insert(w.id).inserted {
            print("  \(w.name.padding(toLength: 24, withPad: " ", startingAt: 0)) \(w.id)  \(w.alreadyConnected ? "connected to this Mac" : "rssi \(w.rssi)")")
        }
    }

    static func connectBLE(_ args: Args) async throws -> HybridHRWatch {
        let central = BLECentral()
        let device = args.options["--device"]
        var target: DiscoveredWatch?
        let stream = try await central.scan()
        let timeout = Task { try? await Task.sleep(nanoseconds: 15_000_000_000); central.stopScan() }
        for await w in stream {
            if device == nil || w.name.localizedCaseInsensitiveContains(device!) || w.id.uuidString == device!.uppercased() {
                target = w
                break
            }
        }
        central.stopScan()
        timeout.cancel()
        guard let target else { throw CLIError("no watch found (is it connected to the phone? only one device can connect at a time)") }
        print("connecting to \(target.name)…")
        let transport = try await central.connect(target.id)
        let key = args.value("--key", env: "HR_KEY").flatMap { Data(hexString: $0) }
        if key == nil { print("note: no --key / HR_KEY; continuing unauthenticated (installs still work)") }
        let watch = HybridHRWatch(transport: transport, secretKey: key)
        try await watch.connect()
        let identity = await watch.identity
        print("connected: \(identity.modelName) fw \(identity.firmware.raw), authenticated: \(await watch.authenticated)")
        return watch
    }

    static func sync(_ args: Args) async throws {
        let watch = try await connectBLE(args)
        guard await watch.authenticated else { throw CLIError("sync needs the watch key (--key or HR_KEY)") }
        try await watch.syncTime()
        print("✓ time set")
        if let config = await watch.configuration {
            print("battery \(config.battery?.percentage ?? -1)%, steps \(config.stepCount ?? 0) / \(config.stepGoal ?? 0)")
        }
        if let result = try await watch.fetchActivity() {
            let steps = result.file.samples.reduce(0) { $0 + $1.stepCount }
            print("activity: \(result.file.samples.count) minutes, \(steps) steps, \(result.file.workouts.count) workouts")
        } else {
            print("no new activity")
        }
        await watch.disconnect()
    }

    // MARK: Simulator

    /// Installs into the in-process simulated watch: validates the container end to end (upload, CRC,
    /// app list) without hardware.
    static func simulate(_ args: Args) async throws {
        guard let path = args.positional.first else { throw CLIError("usage: hrtool simulate <file.wapp>") }
        let data = try Data(contentsOf: url(path))
        let sim = SimulatedWatch()
        let watch = HybridHRWatch(transport: sim, secretKey: SimulatedWatch.demoKey)
        try await watch.connect()
        try await watch.install(data)
        let wapp = try WappFile(data: data)
        guard await watch.installedApps.contains(where: { $0.name == wapp.identifier }) else { throw CLIError("app missing after install") }
        try await watch.startApp(wapp.identifier)
        print("✓ \(wapp.identifier) \(wapp.version) installed on the simulated watch (\(data.count) bytes)")
        print("  note: the simulator validates packaging and transfer; it does not run JerryScript.")
        await watch.disconnect()
    }
}
