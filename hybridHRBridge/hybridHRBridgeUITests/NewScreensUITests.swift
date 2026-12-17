import XCTest

/// Walks the screens added for buttons, notifications, the second time zone and iPhone backup alarms in
/// Demo Mode. With TOUR_DIR set (TEST_RUNNER_TOUR_DIR=<dir> on xcodebuild) it saves a screenshot of each.
final class NewScreensUITests: XCTestCase {
    private var app: XCUIApplication!
    private let tourDir = ProcessInfo.processInfo.environment["TOUR_DIR"]

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-demoMode", "YES"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 20))
    }

    private func snap(_ name: String) {
        guard let dir = tourDir else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    /// Taps the first list row whose label starts with one of `labels` (not the tab bar's buttons).
    private func open(_ labels: String...) {
        let label = labels.joined(separator: " or ")
        let link = app.collectionViews.buttons.matching(NSCompoundPredicate(orPredicateWithSubpredicates:
            labels.map { NSPredicate(format: "label BEGINSWITH %@", $0) })).firstMatch
        for _ in 0..<6 where !link.isHittable { app.swipeUp() }
        XCTAssertTrue(link.waitForExistence(timeout: 5), "no \(label)")
        link.tap()
    }

    private func back() { app.navigationBars.buttons.element(boundBy: 0).tap() }

    @MainActor
    func testButtonsOfferMainMenuAndNotifications() {
        open("Buttons")
        snap("buttons")
        app.swipeUp()
        snap("buttons-2")
        back()
    }

    @MainActor
    func testNotificationAppsAndClear() {
        open("Notifications")
        snap("notifications")
        XCTAssertFalse(app.buttons["Clear Test Notifications from Watch"].isEnabled)
        app.buttons["Send a Test Notification"].tap()
        let clear = app.buttons["Clear Test Notifications from Watch"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: clear)
        waitForExpectations(timeout: 10)
        clear.tap()
        expectation(for: NSPredicate(format: "isEnabled == false"), evaluatedWith: clear)
        waitForExpectations(timeout: 10)

        app.swipeDown()
        open("Apps")
        let messages = app.switches.matching(NSPredicate(format: "label CONTAINS 'Messages'")).firstMatch
        XCTAssertTrue(messages.waitForExistence(timeout: 5))
        if (messages.value as? String) != "1" { messages.switches.firstMatch.tap() }
        snap("notification-apps")
        app.swipeUp(); app.swipeUp()
        let field = app.textFields.firstMatch
        field.tap()
        field.typeText("com.example.chat\n")
        XCTAssertTrue(app.switches.matching(NSPredicate(format: "label CONTAINS 'com.example.chat'")).firstMatch.waitForExistence(timeout: 5))
        snap("notification-apps-custom")
    }

    @MainActor
    func testSecondZone() {
        app.tabBars.buttons["Apps"].tap()
        open("Second Time Zone")
        snap("second-zone")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 3), "search should show without scrolling")
        search.tap(); search.typeText("Lond")
        let london = app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH 'London'")).firstMatch
        XCTAssertTrue(london.waitForExistence(timeout: 5))
        london.tap()
        snap("second-zone-search")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Shown as LON'")).firstMatch.waitForExistence(timeout: 5))
        snap("second-zone-picked")
    }

    @MainActor
    func testAlarmEditorBackup() {
        open("Add an Alarm", "Edit Alarms", "All ")
        XCTAssertTrue(app.buttons["Add Alarm"].waitForExistence(timeout: 5))
        snap("alarms")
        app.collectionViews.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Work'")).firstMatch.tap() // demo alarm
        XCTAssertTrue(app.datePickers.firstMatch.waitForExistence(timeout: 5))
        app.swipeUp()
        let toggle = app.switches["Also ring iPhone"]
        guard toggle.waitForExistence(timeout: 5) else { snap("alarm-editor"); return }
        toggle.switches.firstMatch.tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        _ = app.buttons["iPhone Rings"].waitForExistence(timeout: 5)
        snap("alarm-editor")
    }
}
