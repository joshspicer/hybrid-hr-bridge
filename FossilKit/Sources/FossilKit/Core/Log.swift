import Foundation

/// Pluggable logging so the app can route protocol logs into its own log viewer / exporter.
public enum FossilLogLevel: Int, Comparable, Sendable {
    case trace, debug, info, warning, error
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

public enum FossilLog {
    /// Replace to capture logs. Called from arbitrary threads.
    nonisolated(unsafe) public static var handler: (FossilLogLevel, String, String) -> Void = { level, category, message in
        guard level >= .info else { return }
        print("[\(category)] \(message)")
    }

    public static func trace(_ category: String, _ message: @autoclosure () -> String) { handler(.trace, category, message()) }
    public static func debug(_ category: String, _ message: @autoclosure () -> String) { handler(.debug, category, message()) }
    public static func info(_ category: String, _ message: @autoclosure () -> String) { handler(.info, category, message()) }
    public static func warning(_ category: String, _ message: @autoclosure () -> String) { handler(.warning, category, message()) }
    public static func error(_ category: String, _ message: @autoclosure () -> String) { handler(.error, category, message()) }
}
