import Foundation
import FossilKit

enum ProjectCommands {
    /// hrtool init <dir>: SDK-compatible layout (app.js + build/ with app.json and files/*).
    static func initProject(_ args: Args) throws {
        guard let path = args.positional.first else { throw CLIError("usage: hrtool init <dir> [--id myApp] [--from <existing app dir>]") }
        let dir = url(path)
        let fm = FileManager.default
        if fm.fileExists(atPath: dir.appendingPathComponent("app.js").path) { throw CLIError("\(path) already contains app.js") }
        let id = args.options["--id"] ?? dir.lastPathComponent.replacingOccurrences(of: "[^A-Za-z0-9]", with: "", options: .regularExpression) + "App"
        let title = args.options["--title"] ?? id
        if let from = args.options["--from"] { return try copyProject(from: url(from), to: dir, id: id, title: args.options["--title"]) }
        let build = dir.appendingPathComponent("build/files")
        for sub in ["code", "icons", "layout", "display_name", "config"] {
            try fm.createDirectory(at: build.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        try Template.appJS(title: title).write(to: dir.appendingPathComponent("app.js"), atomically: true, encoding: .utf8)
        try Template.makefile.write(to: dir.appendingPathComponent("Makefile"), atomically: true, encoding: .utf8)
        try Template.gitignore.write(to: dir.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try fm.createDirectory(at: dir.appendingPathComponent("tests"), withIntermediateDirectories: true)
        try Template.test(title: title).write(to: dir.appendingPathComponent("tests/basics.hrtest"), atomically: true, encoding: .utf8)
        // Version octets: [2 = app][major][minor][0] — see WappProject.
        try #"{"identifier": "\#(id)", "version": "2.1.0.0"}"#.write(to: dir.appendingPathComponent("build/app.json"), atomically: true, encoding: .utf8)
        try Template.layout.write(to: build.appendingPathComponent("layout/main_layout"), atomically: true, encoding: .utf8)
        try title.write(to: build.appendingPathComponent("display_name/display_name"), atomically: true, encoding: .utf8)
        for (name, image) in Template.icons() {
            try image.rleImage().write(to: build.appendingPathComponent("icons/\(name)"))
        }
        printNextSteps(id, path)
    }

    static func printNextSteps(_ id: String, _ path: String) {
        print("""
        Created \(id) in \(path)
          try it   hrtool emulate \(path)       (t/m/b press, T/M/B hold, q quit)
          test     hrtool test \(path)          (tests/*.hrtest)
          iterate  hrtool dev \(path)           (rebuild + reinstall on save; export HR_PHONE / HR_TOKEN first)
          ship     hrtool build \(path) && hrtool install \(path)/build/\(id).wapp
        """)
    }

    /// `hrtool init <dir> --from <app>`: copies an existing project as a template, renaming its identifier
    /// everywhere it appears (app.json, code file name, app.js, tests).
    static func copyProject(from source: URL, to dir: URL, id: String, title: String?) throws {
        let fm = FileManager.default
        let old = try AppProjectManifest.identifier(in: source)
        try fm.createDirectory(at: dir.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: source, to: dir)
        for junk in [".hremu", "build/files/code"] { try? fm.removeItem(at: dir.appendingPathComponent(junk)) }
        let files = fm.enumerator(atPath: dir.path)?.allObjects as? [String] ?? []
        for rel in files where rel.hasSuffix(".wapp") { try? fm.removeItem(at: dir.appendingPathComponent(rel)) }
        for rel in ["build/app.json", "app.js", "Makefile"] + files.filter({ $0.hasPrefix("tests/") }) {
            let f = dir.appendingPathComponent(rel)
            guard let text = try? String(contentsOf: f, encoding: .utf8) else { continue }
            try text.replacingOccurrences(of: old, with: id).write(to: f, atomically: true, encoding: .utf8)
        }
        if let title {
            try title.write(to: dir.appendingPathComponent("build/files/display_name/display_name"), atomically: true, encoding: .utf8)
        }
        printNextSteps(id, dir.path)
    }

    /// Finds the SDK build dir for a project (either <dir>/build or <dir> itself).
    static func buildDir(_ path: String) -> URL {
        let dir = url(path)
        let nested = dir.appendingPathComponent("build")
        return FileManager.default.fileExists(atPath: nested.appendingPathComponent("app.json").path) ? nested : dir
    }

    /// hrtool build: jerry-snapshot generate -f '' app.js -o build/files/code/<id>, then pack (SDK Makefile).
    static func build(_ args: Args) throws {
        let path = args.positional.first ?? "."
        let project = url(path)
        let buildDir = buildDir(path)
        let manifest = try JSONDecoder().decode(WappProject.Manifest.self,
                                                from: Data(contentsOf: buildDir.appendingPathComponent("app.json")))
        let source = project.appendingPathComponent("app.js")
        if FileManager.default.fileExists(atPath: source.path) {
            let jerry = try findJerry(args.value("--jerry", env: "JERRY_SNAPSHOT"))
            let codeDir = buildDir.appendingPathComponent("files/code")
            try FileManager.default.createDirectory(at: codeDir, withIntermediateDirectories: true)
            let out = codeDir.appendingPathComponent(manifest.identifier)
            try run(jerry, ["generate", "-f", "", source.path, "-o", out.path])
            let snapshot = try Data(contentsOf: out)
            print("compiled app.js → \(snapshot.count) byte snapshot (\(Snapshot.describe(snapshot)))")
        } else {
            print("no app.js in \(path); packing existing build/files/code")
        }
        let output = args.options["-o"].map(url) ?? buildDir.appendingPathComponent("\(manifest.identifier).wapp")
        try packAndWrite(buildDir, to: output)
    }

    static func pack(_ args: Args) throws {
        guard let path = args.positional.first else { throw CLIError("usage: hrtool pack <dir> [-o out.wapp]") }
        let dir = buildDir(path)
        let wapp = try WappProject.pack(directory: dir)
        try packAndWrite(dir, to: args.options["-o"].map(url) ?? dir.appendingPathComponent("\(wapp.identifier).wapp"))
    }

    private static func packAndWrite(_ dir: URL, to output: URL) throws {
        let wapp = try WappProject.pack(directory: dir)
        guard !wapp.code.isEmpty else { throw CLIError("no code file in \(dir.path)/files/code — run `hrtool build` (needs jerry-snapshot)") }
        let data = wapp.encoded()
        try data.write(to: output)
        print("packed \(wapp.identifier) \(wapp.version) → \(output.path) (\(data.count) bytes)")
    }

    static func unpack(_ args: Args) throws {
        guard args.positional.count == 2 else { throw CLIError("usage: hrtool unpack <file.wapp> <dir>") }
        let wapp = try WappFile(data: Data(contentsOf: url(args.positional[0])))
        try WappProject.unpack(wapp, to: url(args.positional[1]))
        print("unpacked \(wapp.identifier) into \(args.positional[1])")
    }

    static func inspect(_ args: Args) throws {
        guard let path = args.positional.first else { throw CLIError("usage: hrtool inspect <file.wapp>") }
        let data = try Data(contentsOf: url(path))
        let wapp = try WappFile(data: data)
        print("\(wapp.identifier)  v\(wapp.version)  \(wapp.isWatchface ? "watchface" : "app")  \"\(wapp.displayTitle)\"  \(data.count) bytes")
        print(String(format: "  kind byte %d, CRC32C ok, file crc32 %08X", wapp.kindByte, CRC32.checksum(data)))
        func list(_ title: String, _ entries: [WappFile.Entry], _ detail: (WappFile.Entry) -> String) {
            guard !entries.isEmpty else { return }
            print("  \(title):")
            for e in entries { print("    \(e.name.padding(toLength: 22, withPad: " ", startingAt: 0)) \(String(format: "%6d", e.data.count)) B  \(detail(e))") }
        }
        list("code", wapp.code) { Snapshot.describe($0.data) }
        list("icons", wapp.icons) { e in
            GrayImage.decodeRLE(e.data).map { "\($0.width)×\($0.height) RLE" } ?? "not an RLE image"
        }
        list("layout", wapp.layout) { e in
            (try? JSONSerialization.jsonObject(with: e.data.prefix { $0 != 0 })) != nil ? "valid JSON" : "⚠︎ invalid JSON"
        }
        list("display_name", wapp.displayName) { "\"\(String(decoding: $0.data.prefix { $0 != 0 }, as: UTF8.self))\"" }
        list("config", wapp.config) { _ in "" }
    }

    // MARK: helpers

    static func findJerry(_ explicit: String?) throws -> String {
        var candidates: [String] = []
        if let explicit { candidates.append((explicit as NSString).expandingTildeInPath) }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        candidates += path.split(separator: ":").map { "\($0)/jerry-snapshot" }
        candidates += ["\(NSHomeDirectory())/.local/bin/jerry-snapshot", "/opt/homebrew/bin/jerry-snapshot", "/usr/local/bin/jerry-snapshot"]
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return found }
        throw CLIError("""
        jerry-snapshot (JerryScript v2.1.0) not found.
          Build it once with:  tools/build-jerry-snapshot.sh   (installs to ~/.local/bin)
          or pass --jerry <path> / set JERRY_SNAPSHOT.
        """)
    }

    static func run(_ tool: String, _ arguments: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        let err = Pipe()
        p.standardError = err
        p.standardOutput = err // jerry-snapshot reports "Input file … loaded" on stdout; only show it on failure
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let msg = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw CLIError("\((tool as NSString).lastPathComponent) failed (\(p.terminationStatus)): \(msg)")
        }
    }
}

enum AppProjectManifest {
    static func identifier(in dir: URL) throws -> String {
        let manifest = ProjectCommands.buildDir(dir.path).appendingPathComponent("app.json")
        guard let data = try? Data(contentsOf: manifest) else { throw CLIError("\(dir.path) has no build/app.json") }
        return try JSONDecoder().decode(WappProject.Manifest.self, from: data).identifier
    }
}

/// JerryScript snapshot header (jerry-core/api/jerry-snapshot.h, v2.1.0): magic "JRRY" (0x5952524A LE),
/// u32 version (JERRY_SNAPSHOT_VERSION = 24 in v2.1.0), u32 global flags (bit 0 regex literal, bit 1 class literal).
enum Snapshot {
    static func describe(_ data: Data) -> String {
        guard data.count >= 12, data.prefix(4) == Data("JRRY".utf8) else { return "⚠︎ not a JerryScript snapshot" }
        let version = data.u32LE(at: 4), flags = data.u32LE(at: 8)
        var notes = ["JerryScript snapshot v\(version)"]
        if version != 24 { notes.append("⚠︎ expected v24 (JerryScript 2.1.0)") }
        if flags & 0x1 != 0 { notes.append("uses regex literals") }
        return notes.joined(separator: ", ")
    }
}
