import Foundation
import UIKit
import Observation
import InnerLoop
import FossilKit

/// Main-actor façade over `FlightRecorder` for SwiftUI: a ring buffer of recent records plus the
/// app's logging API. FossilKit's text logs (`FossilLog`) and structured trace (`FossilTrace`) are
/// routed here at launch.
@MainActor
@Observable
final class LogManager {
    static let shared = LogManager()

    private(set) var entries: [LogRecord] = []
    private(set) var counts: [LogRecord.Level: Int] = [:]
    let recorder = FlightRecorder.shared
    private let maxEntries = 15_000

    private init() {
        let recorder = recorder
        recorder.onBatch = { [weak self] batch in self?.append(batch) }

        // InnerLoop: shake-to-report and optional remote endpoint (messages only, not packets).
        EndpointManager.defaultHost = "localhost"
        EndpointManager.defaultPort = 7990
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        InnerLoop.shared.initialize(with: InnerLoopConfiguration(
            appId: FlightRecorder.subsystem, sharedSecret: "hybrid-hr-bridge-dev", enableShakeGesture: true,
            environment: "development", appVersion: version))

        FossilLog.handler = { level, category, message in
            let l: LogRecord.Level = switch level {
            case .trace: .trace
            case .debug: .debug
            case .info: .info
            case .warning: .warning
            case .error: .error
            }
            recorder.record(l, .log, category, message)
            if level >= .info { LogManager.forwardToInnerLoop(l, category, message) }
        }
        FossilTrace.handler = { recorder.record($0) }

        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        info("App", "Hybrid HR Bridge \(version) (\(build)) — recording to \(recorder.sessionFile.lastPathComponent)")
        info("App", "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion) on \(DiagnosticsBundle.machine()), "
             + "locale \(Locale.current.identifier), time zone \(TimeZone.current.identifier)")
    }

    private func append(_ batch: [LogRecord]) {
        entries.append(contentsOf: batch)
        for r in batch { counts[r.level, default: 0] += 1 }
        if entries.count > maxEntries { entries.removeFirst(entries.count - maxEntries) }
    }

    nonisolated private static func forwardToInnerLoop(_ level: LogRecord.Level, _ category: String, _ message: String) {
        switch level {
        case .warning: InnerLoop.shared.warning(category, message)
        case .error: InnerLoop.shared.error(category, message)
        default: InnerLoop.shared.info(category, message)
        }
    }

    // MARK: Logging API

    func debug(_ category: String, _ message: String) { recorder.record(.debug, .log, category, message) }
    func info(_ category: String, _ message: String) { emit(.info, category, message) }
    func warning(_ category: String, _ message: String) { emit(.warning, category, message) }
    func error(_ category: String, _ message: String) { emit(.error, category, message) }

    private func emit(_ level: LogRecord.Level, _ category: String, _ message: String) {
        recorder.record(level, .log, category, message)
        Self.forwardToInnerLoop(level, category, message)
    }

    /// A user note in the timeline ("pressed top button now") — nRF Logger-style marker.
    func mark(_ note: String) {
        recorder.record(.info, .marker, "Marker", "📍 " + (note.isEmpty ? "marker" : note))
    }

    func clear() {
        entries.removeAll()
        counts.removeAll()
    }

    var categories: [String] { Array(Set(entries.map(\.cat))).sorted() }

    func text(lines: Int? = nil) -> String {
        let slice = lines.map { Array(entries.suffix($0)) } ?? entries
        return slice.map(\.line).joined(separator: "\n")
    }
}

/// Shorthand used throughout the app.
@MainActor let log = LogManager.shared
