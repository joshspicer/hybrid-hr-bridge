import AppIntents

/// Focus filter: Settings ▸ Focus ▸ (a Focus) ▸ Add Filter ▸ Hybrid HR Bridge.
///
/// iOS runs `perform()` in the background when that Focus turns on or off, so the watchface's moon icon
/// follows Focus without this app being open. Focus status (FocusStatus.swift) covers anyone who hasn't
/// added the filter, but only while the app runs; once the filter has run, it decides.
///
/// When the Focus turns off, iOS calls `perform()` again; `SetFocusFilterIntent.current` then no longer
/// returns a filter. Both are logged so the behaviour can be checked on a device.
struct WatchFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Hybrid HR Watch"
    static let description: IntentDescription? = "Shows a moon on the At a Glance watchface while this Focus is on."

    @Parameter(title: "Show moon on watch", default: true)
    var showMoon: Bool

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: showMoon ? "Moon on watch" : "Nothing on watch")
    }

    func perform() async throws -> some IntentResult {
        let current = try? await Self.current
        let active = showMoon && current != nil
        await MainActor.run {
            let model = AppModel.shared
            log.info("Focus", "filter ran: showMoon=\(showMoon), current filter \(current == nil ? "none" : "set") → moon \(active ? "on" : "off")")
            model.settings.focusActive = active
            model.settings.focusFilterSeen = true
        }
        // Tell the watch now if it's reachable; otherwise the next connection sends it.
        if await AppModel.shared.ensureConnected(timeout: 10) { await AppModel.shared.updateWatchFace() }
        return .result()
    }
}
