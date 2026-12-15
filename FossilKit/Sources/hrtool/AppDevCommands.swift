import Foundation
import FossilKit
import AppEmulator

/// The app-development loop: `check` (lint + ES5 compile), `emulate` (run app.js on the Mac),
/// `test` (scripted emulator tests in tests/*.hrtest) and `dev` (rebuild + reinstall on save).
enum AppDevCommands {
    // MARK: check

    /// Returns false if there are errors.
    @discardableResult
    static func check(_ args: Args, quiet: Bool = false) throws -> Bool {
        let project = try AppProject(directory: url(args.positional.first ?? "."))
        // The real ES5 check: compile with the watch's compiler when it's installed.
        var compiled = false
        var compileFindings: [AppLinter.Finding] = []
        if let jerry = try? ProjectCommands.findJerry(args.value("--jerry", env: "JERRY_SNAPSHOT")) {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("hrtool-check-\(getpid())")
            defer { try? FileManager.default.removeItem(at: tmp) }
            do {
                try ProjectCommands.run(jerry, ["generate", "-f", "", project.directory.appendingPathComponent("app.js").path, "-o", tmp.path])
                compiled = true
            } catch {
                compileFindings.append(.init(level: .error, message: "jerry-snapshot can't compile app.js: \(error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines))"))
            }
        } else {
            compileFindings.append(.init(level: .info, message: "jerry-snapshot not installed, so ES5 syntax wasn't compile-checked (tools/build-jerry-snapshot.sh)"))
        }
        let findings = compileFindings + AppLinter.check(project, syntaxHints: !compiled)
        let errors = findings.filter { $0.level == .error }.count
        let warnings = findings.filter { $0.level == .warning }.count
        for f in findings where !(quiet && f.level == .info) { print("  \(f)") }
        if !quiet || errors + warnings > 0 {
            print(errors == 0 ? "✓ \(project.identifier): \(warnings == 0 ? "no problems" : "\(warnings) warning(s)")" : "✘ \(project.identifier): \(errors) error(s), \(warnings) warning(s)")
        }
        return errors == 0
    }

    // MARK: emulate

    static func emulate(_ args: Args) throws {
        let dir = url(args.positional.first ?? ".")
        let project = try AppProject(directory: dir)
        let work = workDirectory(dir)
        let start = try args.options["--start"].map(parseStart)
        let emulator = try AppEmulator(project: project, startDate: start ?? Date(),
                                       persistence: args.flags.contains("--fresh") ? nil : work.appendingPathComponent("persist.json"))
        let printer = EntryPrinter()
        emulator.onEntry = printer.print
        let screen = args.options["-o"].map(url) ?? work.appendingPathComponent("screen.png")

        if let script = args.options["--do"] {
            let parsed = try EmulatorStep.parseScript(script)
            let failures = emulator.run(parsed.steps, snapshotDirectory: work)
            try save(emulator, to: screen)
            failures.forEach { print("✘ \($0)") }
            if !failures.isEmpty { exit(1) }
        } else if isatty(STDIN_FILENO) == 1 {
            try interactive(emulator, screen: screen)
        } else {
            emulator.open()
            try save(emulator, to: screen)
        }
    }

    private static func interactive(_ emulator: AppEmulator, screen: URL) throws {
        print("""
        Keys: t/m/b press top/middle/bottom · T/M/B hold · f flick · d double-tap · w +1s · W +1min
              o open · c close · q quit.  Screen: \(screen.path)
        """)
        emulator.open()
        try save(emulator, to: screen)
        Terminal.raw {
            while let key = Terminal.readKey() {
                switch key {
                case "t": emulator.press(.top)
                case "m": emulator.press(.middle)
                case "b": emulator.press(.bottom)
                case "T": emulator.press(.top, hold: true)
                case "M": emulator.press(.middle, hold: true)
                case "B": emulator.press(.bottom, hold: true)
                case "f": emulator.send("flick_away")
                case "d": emulator.send("double_tap")
                case "w": emulator.advance(ms: 1000)
                case "W": emulator.advance(ms: 60_000)
                case "o": emulator.open()
                case "c": emulator.close()
                case "q", "\u{3}", "\u{4}": return
                default: continue
                }
                try? save(emulator, to: screen)
            }
        }
    }

    // MARK: test

    /// Virtual start for tests without `@start`: 2026-12-14 06:00 UTC, so runs are repeatable.
    static let defaultTestStart = Date(timeIntervalSince1970: 1_797_400_800)

    /// Runs tests/*.hrtest; returns false if any failed.
    @discardableResult
    static func test(_ args: Args) throws -> Bool {
        let dir = url(args.positional.first ?? ".")
        let project = try AppProject(directory: dir)
        let testsDir = dir.appendingPathComponent("tests")
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: testsDir.path)) ?? []).filter { $0.hasSuffix(".hrtest") }.sorted()
        guard !files.isEmpty else { throw CLIError("no tests in \(testsDir.path) — add files like tests/basics.hrtest (see `hrtool help`)") }
        let work = workDirectory(dir)
        var failed = 0
        for file in files {
            let name = String(file.dropLast(".hrtest".count))
            let parsed = try EmulatorStep.parseScript(String(contentsOf: testsDir.appendingPathComponent(file), encoding: .utf8))
            let emulator = try AppEmulator(project: project, startDate: parsed.start ?? defaultTestStart)
            let failures = emulator.run(parsed.steps, snapshotDirectory: work)
            if failures.isEmpty {
                print("✔︎ \(name)")
                if args.flags.contains("--verbose") { emulator.entries.forEach { print("     \($0)") } }
            } else {
                failed += 1
                print("✘ \(name)")
                failures.forEach { print("    \($0)") }
                print("    timeline:")
                emulator.entries.suffix(12).forEach { print("      \($0)") }
                let shot = work.appendingPathComponent("\(name)-failed.png")
                try? save(emulator, to: shot) // prints the image inline, or its path
            }
        }
        print(failed == 0 ? "✓ \(files.count) test(s) passed" : "✘ \(failed) of \(files.count) failed")
        return failed == 0
    }

    // MARK: dev

    /// Watches the project; on every save: check → test (if any) → build → install and open on the watch.
    static func dev(_ args: Args) async throws {
        setvbuf(stdout, nil, _IOLBF, 0) // line-buffered, so output piped to a file or editor task shows up live
        let path = args.positional.first ?? "."
        let dir = url(path)
        let project = try AppProject(directory: dir)
        let toPhone = args.value("--phone", env: "HR_PHONE") != nil && !args.flags.contains("--emulate")
        print("watching \(dir.path) — \(toPhone ? "installing to the watch through the phone" : "emulator only (set HR_PHONE/HR_TOKEN to install on the watch)") · Ctrl-C to stop")
        if toPhone { print("tip: `hrtool logs -f --grep \(project.identifier)` in another terminal shows what the app sends") }
        var last = Date.distantPast
        while true {
            let modified = newestModification(in: dir)
            if modified > last {
                last = modified
                print("\n── \(Date().formatted(date: .omitted, time: .standard)) ──")
                await cycle(path, args, toPhone: toPhone)
            }
            try await Task.sleep(nanoseconds: 400_000_000)
        }
    }

    private static func cycle(_ path: String, _ args: Args, toPhone: Bool) async {
        do {
            guard try check(Args([path]), quiet: true) else { return }
            let dir = url(path)
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent("tests").path) {
                guard try test(Args([path])) else { return }
            } else {
                let emulator = try AppEmulator(project: AppProject(directory: dir))
                emulator.open()
                try save(emulator, to: workDirectory(dir).appendingPathComponent("screen.png"))
                print("emulator: \(emulator.frame?.texts.joined(separator: " · ") ?? "nothing drawn")\(emulator.errors.isEmpty ? "" : " — \(emulator.errors.count) error(s)")")
            }
            guard toPhone else { return }
            try ProjectCommands.build(Args([path]))
            let manifest = try AppProject(directory: dir)
            let wapp = ProjectCommands.buildDir(path).appendingPathComponent("\(manifest.identifier).wapp")
            try await InstallCommands.install(Args([wapp.path] + passthrough(args)))
            // Open it on the watch (Gadgetbridge startAppOnWatch → WatchJSON.startApp).
            let start = String(decoding: try WatchJSON.serialize(WatchJSON.startApp(manifest.identifier)), as: UTF8.self)
            try await InstallCommands.json(Args([start] + passthrough(args)))
        } catch {
            print("✘ \(error.localizedDescription)")
        }
    }

    // MARK: helpers

    private static func passthrough(_ args: Args) -> [String] {
        ["--phone", "--token"].flatMap { k in args.options[k].map { [k, $0] } ?? [] }
    }

    static func workDirectory(_ dir: URL) -> URL {
        let w = dir.appendingPathComponent(".hremu")
        try? FileManager.default.createDirectory(at: w, withIntermediateDirectories: true)
        return w
    }

    static func save(_ emulator: AppEmulator, to file: URL) throws {
        guard let frame = emulator.frame else { return }
        try frame.png().write(to: file)
        Terminal.showImage(frame.png(), fallbackPath: file.path)
    }

    private static func parseStart(_ s: String) throws -> Date {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"
        guard let d = f.date(from: s) else { throw CLIError("--start takes \"yyyy-MM-dd HH:mm\"") }
        return d
    }

    private static func newestModification(in dir: URL) -> Date {
        let fm = FileManager.default
        var newest = Date.distantPast
        let roots = [dir.appendingPathComponent("app.js"), dir.appendingPathComponent("build/files"), dir.appendingPathComponent("tests")]
        for root in roots {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDir) else { continue }
            // (enumerator(atPath:) on a plain file yields nothing rather than nil, so handle files explicitly)
            let paths = isDir.boolValue
                ? (fm.enumerator(atPath: root.path)?.allObjects as? [String] ?? []).map { root.appendingPathComponent($0).path }
                : [root.path]
            for p in paths where !p.contains("/code/") {
                if let d = (try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date, d > newest { newest = d }
            }
        }
        return newest
    }

    /// Prints emulator entries as they happen.
    final class EntryPrinter {
        let color = isatty(STDOUT_FILENO) == 1
        func print(_ e: AppEmulator.Entry) {
            let tint: String
            switch e.kind {
            case .error: tint = "31"
            case .request, .notify: tint = "36"
            case .draw: tint = "32"
            case .hands: tint = "33"
            default: tint = "2"
            }
            Swift.print(color ? "\u{1B}[\(tint)m\(e)\u{1B}[0m" : "\(e)")
        }
    }
}
