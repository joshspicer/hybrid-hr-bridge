import Foundation
import UIKit
import MetricKit
import FossilKit

/// One-tap "send me everything" bundle (Gadgetbridge's "Share log", extended): recent session logs,
/// crash/hang reports, raw activity files and a JSON summary of the app, phone and watch.
/// The watch key is never included; the dev-server token is redacted.
@MainActor
enum DiagnosticsBundle {
    static func make(model: AppModel) throws -> URL {
        let fm = FileManager.default
        let stamp = Int(Date().timeIntervalSince1970)
        let root = fm.temporaryDirectory.appendingPathComponent("hybridhr-diagnostics-\(stamp)", isDirectory: true)
        try? fm.removeItem(at: root)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        FlightRecorder.shared.flush()
        let logs = root.appendingPathComponent("logs", isDirectory: true)
        try fm.createDirectory(at: logs, withIntermediateDirectories: true)
        for url in FlightRecorder.shared.sessions().prefix(5) {
            try? fm.copyItem(at: url, to: logs.appendingPathComponent(url.lastPathComponent))
        }
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        copyNewest(from: docs.appendingPathComponent("activity-raw"), to: root.appendingPathComponent("activity-raw"), count: 5)
        copyNewest(from: MetricKitCollector.directory, to: root.appendingPathComponent("metrickit"), count: 10)

        let summary = try JSONSerialization.data(withJSONObject: summary(model: model), options: [.prettyPrinted, .sortedKeys])
        try summary.write(to: root.appendingPathComponent("summary.json"))
        try Data(log.text(lines: 3000).utf8).write(to: root.appendingPathComponent("recent.txt"))

        return try zip(root)
    }

    static func summary(model: AppModel) -> [String: Any] {
        var s = model.statusSummary
        let info = Bundle.main.infoDictionary ?? [:]
        s["app"] = ["version": info["CFBundleShortVersionString"] ?? "?", "build": info["CFBundleVersion"] ?? "?", "commit": GitCommit.hash]
        s["phone"] = ["system": "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)", "model": machine()]
        s["generated"] = ISO8601Format.string(from: Date())
        s["link"] = model.linkSummary
        s["recentFailures"] = log.entries.filter { $0.kind == .request && $0.err != nil }.suffix(20).map(\.line)
        if var settings = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(model.settings))) as? [String: Any] {
            settings["devServerToken"] = "<redacted>"
            s["settings"] = settings
        }
        return s
    }

    /// Hardware identifier, e.g. "iPhone17,1".
    static func machine() -> String {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return sim + " (Simulator)" }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private static func copyNewest(from: URL, to: URL, count: Int) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: from, includingPropertiesForKeys: nil), !files.isEmpty else { return }
        try? fm.createDirectory(at: to, withIntermediateDirectories: true)
        for f in files.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }).prefix(count) {
            try? fm.copyItem(at: f, to: to.appendingPathComponent(f.lastPathComponent))
        }
    }

    /// Zips a directory using the system's built-in archiver (NSFileCoordinator `.forUploading`).
    static func zip(_ directory: URL) throws -> URL {
        var result: Result<URL, Error> = .failure(CocoaError(.fileWriteUnknown))
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: directory, options: [.forUploading], error: &coordinationError) { zipped in
            let dest = directory.deletingLastPathComponent().appendingPathComponent(directory.lastPathComponent + ".zip")
            try? FileManager.default.removeItem(at: dest)
            result = Result { try FileManager.default.copyItem(at: zipped, to: dest); return dest }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }
}

/// Collects crash, hang and CPU/disk-exception reports from MetricKit (delivered on the next launch)
/// into Documents/Logs/metrickit and notes them in the flight recorder.
final class MetricKitCollector: NSObject, MXMetricManagerSubscriber {
    static let shared = MetricKitCollector()

    nonisolated static var directory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/metrickit", isDirectory: true)
    }

    func start() {
        MXMetricManager.shared.add(self)
    }

    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let dir = Self.directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for p in payloads {
            let name = "diagnostic-\(Int(p.timeStampEnd.timeIntervalSince1970)).json"
            try? p.jsonRepresentation().write(to: dir.appendingPathComponent(name))
            let crashes = p.crashDiagnostics?.count ?? 0
            let hangs = p.hangDiagnostics?.count ?? 0
            FlightRecorder.shared.record(crashes > 0 ? .error : .warning, .log, "MetricKit",
                                         "previous run: \(crashes) crash(es), \(hangs) hang(s) — saved \(name)")
        }
    }

    nonisolated func didReceive(_ payloads: [MXMetricPayload]) {}
}
