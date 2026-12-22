import XCTest

/// Runs on a phone paired with a real watch (no Demo Mode), and only with REAL_WATCH=1
/// (TEST_RUNNER_REAL_WATCH=1 on xcodebuild). It changes nothing the user set: it sends one test notification
/// and clears it, then only looks at the new screens, attaching a screenshot of each.
final class RealWatchUITests: XCTestCase {
    private var app: XCUIApplication!
    private let env = ProcessInfo.processInfo.environment

    override func setUpWithError() throws {
        try XCTSkipUnless(env["REAL_WATCH"] == "1", "needs a real watch: set TEST_RUNNER_REAL_WATCH=1")
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 60), "watch didn't connect")
    }

    /// Kept in the test results (xcresulttool export attachments); also written to TOUR_DIR when that's set.
    private func snap(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "real-\(name)"; shot.lifetime = .keepAlways
        add(shot)
        guard let dir = env["TOUR_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("real-\(name).png"))
    }

    @MainActor
    func testSendAndClearTestNotification() {
        app.openRow("Notifications")
        let clear = app.buttons["Clear Test Notifications from Watch"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        app.buttons["Send a Test Notification"].tap()
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: clear)
        waitForExpectations(timeout: 20)
        snap("notifications-sent")
        sleep(5) // long enough to see it arrive on the watch
        clear.tap()
        expectation(for: NSPredicate(format: "isEnabled == false"), evaluatedWith: clear)
        waitForExpectations(timeout: 20)
        snap("notifications-cleared")
        app.openRow("Apps")
        snap("notification-apps")
    }

    @MainActor
    func testLookAtButtonsAndSecondZone() {
        app.openRow("Buttons")
        snap("buttons")
        app.swipeUp()
        snap("buttons-2")
        app.tabBars.buttons["Apps"].tap()
        app.openRow("Second Time Zone")
        snap("second-zone")
    }
}
