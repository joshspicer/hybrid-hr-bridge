import XCTest

/// Saves a screenshot of every screen for review by eye. Only with TOUR_DIR set:
///   TEST_RUNNER_TOUR_DIR=/tmp/tour xcodebuild test … -only-testing:hybridHRBridgeUITests/ScreenTourUITests
final class ScreenTourUITests: XCTestCase {
    private let pages = ["buttons", "notifications", "replies", "goals", "workouts", "general", "alarms", "about"]
    private let tabs = ["watch", "activity", "apps", "settings", "developer"]
    private let largeText = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]

    override func setUpWithError() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["TOUR_DIR"] == nil, "set TEST_RUNNER_TOUR_DIR to take screenshots")
    }

    @MainActor func testLight() { tour("light", .light) }
    @MainActor func testDark() { tour("dark", .dark) }
    @MainActor func testLargeText() { tour("large", .light, extra: largeText) }

    @MainActor func testFirstRun() {
        let app = launch(settings: "{}", demo: false)
        app.snap("state-first-run")
        app.terminate()
        launch(largeText, settings: "{}", demo: false).snap("state-first-run-large")
    }

    /// A paired watch that can't be reached (the simulator has no Bluetooth).
    @MainActor func testUnreachableWatch() {
        let app = launch(settings: #"{"knownWatch":{"id":"11111111-2222-3333-4444-555555555555","name":"Skagen Hybrid","isDemo":false}}"#, demo: false)
        app.snap("state-unreachable-1")
        sleep(4)
        app.snap("state-unreachable-2")
        app.tabBars.buttons["Apps"].tap(); app.snap("state-unreachable-apps")
        app.tabBars.buttons["Activity"].tap(); app.snap("state-unreachable-activity")
    }

    @MainActor func testDisconnected() {
        let app = launch()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 20))
        app.buttons["Watch actions"].firstMatch.tap()
        app.snap("state-menu")
        app.buttons["Disconnect"].tap()
        XCTAssertTrue(app.buttons["connect"].waitForExistence(timeout: 10))
        app.snap("state-disconnected")
        app.tabBars.buttons["Activity"].tap()
        let window = app.windows.firstMatch // pull to refresh with no watch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
            .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)))
        XCTAssertTrue(app.staticTexts["Not connected to a watch"].waitForExistence(timeout: 5), "a failed sync should say so")
        app.snap("state-sync-failed")
        app.tabBars.buttons["Watch"].tap()
        app.openRow("Vibration & Units")
        app.buttons["High"].tap()
        app.snap("state-edit-while-disconnected")
    }

    // MARK: Helpers

    @MainActor private func tour(_ look: String, _ appearance: XCUIDevice.Appearance, extra: [String] = []) {
        XCUIDevice.shared.appearance = appearance
        defer { XCUIDevice.shared.appearance = .light }
        for tab in tabs { scrollThrough(launch(["-startTab", tab] + extra), "\(look)-tab-\(tab)", screens: 3) }
        for page in pages { scrollThrough(launch(["-openPage", page] + extra), "\(look)-\(page)", screens: 2) }
        for (tab, row) in [("watch", "Notifications"), ("apps", "Second Time Zone"), ("apps", "Airport Weather"), ("apps", "About This Face"), ("settings", "Permissions")] {
            let app = launch(["-startTab", tab] + extra)
            sleep(2)
            app.openRow(row)
            if row == "Notifications" { app.openRow("Apps") }
            scrollThrough(app, "\(look)-\(row == "Notifications" ? "notification-apps" : row.lowercased().replacingOccurrences(of: " ", with: "-"))", screens: 2)
        }
    }

    @MainActor private func scrollThrough(_ app: XCUIApplication, _ name: String, screens: Int) {
        sleep(2)
        for i in 1...screens {
            app.snap("\(name)-\(i)")
            if i < screens { app.scrollDown(); app.scrollDown() }
        }
        app.terminate()
    }

    /// `settings` (JSON) replaces the saved ones: a launch argument overrides the stored UserDefaults value.
    @MainActor private func launch(_ arguments: [String] = [], settings: String? = nil, demo: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments + (demo ? ["-demoMode", "YES"] : [])
        if let settings { app.launchArguments += ["-settings.v1", "<" + settings.utf8.map { String(format: "%02x", $0) }.joined() + ">"] }
        app.launch()
        return app
    }
}
