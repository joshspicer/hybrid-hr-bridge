import AppIntents
import FossilKit

/// Shared plumbing for Siri / Shortcuts actions. Intents run in the app's process (launched in the
/// background if needed), so they use `AppModel.shared` and its watch connection.
enum IntentError: Error, CustomLocalizedStringResourceConvertible {
    case noWatch
    case notConnected
    case notFound(String)
    case failed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noWatch: "Pair a watch in Hybrid HR Bridge first."
        case .notConnected: "Your watch isn't connected. Make sure it's nearby and try again."
        case .notFound(let what): "Couldn't find \(what)."
        case .failed(let message): "The watch didn't accept that: \(message)"
        }
    }
}

enum IntentSupport {
    /// The connected watch, connecting first if needed.
    static func watch(_ action: String) async throws -> HybridHRWatch {
        let model = AppModel.shared
        log.info("Intent", "▶︎ \(action)")
        guard model.settings.knownWatch != nil else { throw IntentError.noWatch }
        guard await model.ensureConnected(), let w = model.watch else {
            log.warning("Intent", "\(action): watch not connected")
            throw IntentError.notConnected
        }
        return w
    }

    /// Runs a watch operation, logging the outcome and turning errors into a spoken reason.
    static func run<T>(_ action: String, _ body: (HybridHRWatch) async throws -> T) async throws -> T {
        let w = try await watch(action)
        do {
            let result = try await body(w)
            log.info("Intent", "✔︎ \(action)")
            return result
        } catch {
            log.error("Intent", "✘ \(action): \(error.localizedDescription)")
            throw IntentError.failed(error.localizedDescription)
        }
    }
}

/// Day of the week for alarm repeats (Calendar numbering: Sunday = 1).
enum WeekdayOption: Int, AppEnum, CaseIterable {
    case sunday = 1, monday, tuesday, wednesday, thursday, friday, saturday

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Day"
    static let caseDisplayRepresentations: [WeekdayOption: DisplayRepresentation] = [
        .sunday: "Sunday", .monday: "Monday", .tuesday: "Tuesday", .wednesday: "Wednesday",
        .thursday: "Thursday", .friday: "Friday", .saturday: "Saturday",
    ]
}

enum OnOff: String, AppEnum {
    case on, off
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "On or off"
    static let caseDisplayRepresentations: [OnOff: DisplayRepresentation] = [.on: "on", .off: "off"]
}
