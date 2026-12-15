import Foundation
import FossilKit

// hrtool — build, inspect and install Fossil Hybrid HR apps.

let usage = """
hrtool — Fossil Hybrid HR app toolkit

PROJECT
  hrtool init <dir> [--id myApp] [--title "My App"] [--from <app dir>]   create a project (or copy an existing one)
  hrtool check <dir>                     lint + ES5 compile check (jerry-snapshot)
  hrtool emulate <dir> [--do "open; press middle"] [-o screen.png] [--start "yyyy-MM-dd HH:mm"] [--fresh]
                                         run app.js on the Mac; interactive keys t/m/b, T/M/B, w/W, q
  hrtool test <dir> [--verbose]          run tests/*.hrtest in the emulator
  hrtool dev <dir> [--emulate]           on every save: check, test, build, install + open on the watch
  hrtool build <dir> [--jerry <path>] [-o out.wapp]                  compile app.js + pack
  hrtool pack <dir> [-o out.wapp]                                    pack an SDK build/ dir
  hrtool unpack <file.wapp> <dir>                                    extract to an SDK build/ dir
  hrtool inspect <file.wapp>                                         show contents

IMAGES
  hrtool icon <in.png> <out> [--size 24] [--invert]                  PNG → RLE icon
  hrtool background <in.png> <out>                                   PNG → 240×240 raw background
  hrtool preview <icon-or-wapp> [--name !icon_lg] -o out.png         render an RLE icon to PNG

INSTALL (phone dev server: Settings ▸ Developer ▸ Dev Server in the app)
  hrtool install <file.wapp> --phone http://<iphone>:8080 --token <token>
  hrtool json '<json>' --phone … --token …                           push raw JSON to the watch
  hrtool status --phone … --token …
  hrtool alarms [list] | add 07:30 [--days mon,fri|weekdays|daily] [--title Gym] | on|off <HH:MM|id|all> | clear

LOGS (phone dev server)
  hrtool logs [-f] [--level debug] [--packets] [--cat BLE,Request] [--grep text] [--lines 300] [--json] [--bytes]
                                     recent log, or follow live with -f (reconnects automatically)
  hrtool mark "pressing top button"   add a marker to the phone's log timeline
  hrtool diag [-o bundle.zip]         download the diagnostics bundle (session logs, crash reports, summary)
  hrtool decode <session.jsonl> [--packets] [--level L] [--grep T] [--req ID]   read a saved session log
  hrtool decode --hex 030200 --ch 0005 [--rx]                                   explain one raw packet

DIRECT BLUETOOTH (Mac ↔ watch; disconnect the phone app first)
  hrtool scan
  hrtool install <file.wapp> --ble [--key <32 hex>] [--device <name|uuid>]
  hrtool sync --ble [--key …]                                         time + activity summary
  add --trace to any --ble command to print every packet, decoded, with request spans

SIMULATOR
  hrtool simulate <file.wapp>                 install into the built-in simulated watch and report

Environment: HR_KEY (watch key), HR_PHONE, HR_TOKEN, JERRY_SNAPSHOT (compiler path)
"""

struct Args {
    var positional: [String] = []
    var options: [String: String] = [:]
    var flags: Set<String> = []

    init(_ raw: [String]) {
        var i = 0
        let valued: Set<String> = ["--id", "--title", "--jerry", "-o", "--size", "--phone", "--token", "--key", "--device", "--name",
                                "--level", "--cat", "--days", "--grep", "--lines", "--hex", "--ch", "--req", "--do", "--start", "--from"]
        while i < raw.count {
            let a = raw[i]
            if valued.contains(a), i + 1 < raw.count {
                options[a] = raw[i + 1]; i += 2
            } else if a.hasPrefix("-") {
                flags.insert(a); i += 1
            } else {
                positional.append(a); i += 1
            }
        }
    }

    func value(_ key: String, env: String? = nil) -> String? {
        options[key] ?? env.flatMap { ProcessInfo.processInfo.environment[$0] }
    }
}

struct CLIError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

func url(_ path: String) -> URL { URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }

FossilLog.handler = { level, category, message in
    guard ProcessInfo.processInfo.environment["HR_VERBOSE"] != nil || level >= .warning else { return }
    FileHandle.standardError.write(Data("[\(category)] \(message)\n".utf8))
}

// `--trace` (or HR_TRACE=1): print every BLE packet with its protocol decode and request spans.
if CommandLine.arguments.contains("--trace") || ProcessInfo.processInfo.environment["HR_TRACE"] != nil {
    let printer = LogCommands.Printer(color: isatty(STDERR_FILENO) == 1, hex: false)
    FossilTrace.handler = { event in
        switch event {
        case .packet(let p):
            printer.note("\(p.direction == .tx ? "→" : p.direction == .read ? "⇠" : "←")\(p.characteristic) \(p.summary)  [\(p.data.hex.prefix(64))]", prefix: false)
        case .requestStarted(let id, let name): printer.note("▶︎ #\(id) \(name)", prefix: false)
        case .requestFinished(let id, let name, let d, let err):
            printer.note("\(err == nil ? "✔︎" : "✘") #\(id) \(name) \(Int(d * 1000)) ms\(err.map { " — \($0)" } ?? "")", prefix: false)
        case .phase(let p): printer.note("phase \(p)", prefix: false)
        case .link(let s), .event(let s): printer.note(s, prefix: false)
        }
    }
}

else {
    // Without --trace, still report failed protocol requests.
    FossilTrace.handler = { event in
        if case .requestFinished(_, let name, let d, let err?) = event {
            FileHandle.standardError.write(Data("[Session] ✘ \(name) after \(String(format: "%.2f", d))s: \(err)\n".utf8))
        }
    }
}

let argv = Array(CommandLine.arguments.dropFirst())
guard let command = argv.first else { print(usage); exit(0) }
let args = Args(Array(argv.dropFirst()))

do {
    switch command {
    case "init": try ProjectCommands.initProject(args)
    case "build": try ProjectCommands.build(args)
    case "pack": try ProjectCommands.pack(args)
    case "unpack": try ProjectCommands.unpack(args)
    case "inspect": try ProjectCommands.inspect(args)
    case "check": if try !AppDevCommands.check(args) { exit(1) }
    case "emulate": try AppDevCommands.emulate(args)
    case "test": if try !AppDevCommands.test(args) { exit(1) }
    case "dev": try await AppDevCommands.dev(args)
    case "icon", "background": try ImageCommands.convert(args, background: command == "background")
    case "preview": try ImageCommands.preview(args)
    case "install": try await InstallCommands.install(args)
    case "json": try await InstallCommands.json(args)
    case "status": try await InstallCommands.status(args)
    case "scan": try await InstallCommands.scan(args)
    case "sync": try await InstallCommands.sync(args)
    case "simulate": try await InstallCommands.simulate(args)
    case "logs": try await LogCommands.logs(args)
    case "decode": try LogCommands.decode(args)
    case "diag": try await LogCommands.diag(args)
    case "mark": try await LogCommands.mark(args)
    case "alarms": try await AlarmCommands.run(args)
    case "help", "-h", "--help": print(usage)
    default: fail("unknown command '\(command)'. Run `hrtool help`.")
    }
} catch {
    fail(error.localizedDescription)
}
