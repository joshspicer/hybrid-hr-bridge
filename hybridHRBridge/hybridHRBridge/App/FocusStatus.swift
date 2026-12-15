import Intents

/// Focus status (INFocusStatusCenter): whether any Focus is on, after the "Focus status" permission.
/// Reading it also needs the Communication Notifications capability (hybridHRBridge.entitlements) and
/// NSFocusStatusUsageDescription, per developer reports (developer.apple.com/forums/thread/685744,
/// /thread/856012). App Store Connect then also wants INSendMessageIntent in NSUserActivityTypes
/// (ITMS-90894, build 85), declared in hybridHRBridge-Info.plist. iOS only answers while the app runs, so it's read on foreground, pull to refresh
/// and background refresh.
///
/// The Focus filter (Intents/FocusFilter.swift) still wins once it's set up: it runs in the background
/// as a Focus changes, and can be on for some Focuses and not others; status only says "a Focus is on".
@MainActor
enum FocusStatus {
    static var authorization: INFocusStatusAuthorizationStatus { INFocusStatusCenter.default.authorizationStatus }

    static func requestAuthorization() async -> INFocusStatusAuthorizationStatus {
        await withCheckedContinuation { done in
            INFocusStatusCenter.default.requestAuthorization { done.resume(returning: $0) }
        }
    }

    /// Updates the face's moon from Focus status if allowed and no Focus filter decides it.
    static func refresh(_ model: AppModel) {
        guard authorization == .authorized, !model.settings.focusFilterSeen,
              let focused = INFocusStatusCenter.default.focusStatus.isFocused else { return }
        if model.settings.focusActive != focused {
            log.info("Focus", "Focus status: \(focused ? "a Focus is on" : "no Focus") → moon \(focused ? "on" : "off")")
            model.settings.focusActive = focused
        }
    }
}
