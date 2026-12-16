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

    private func open(_ label: String) {
        let link = app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        for _ in 0..<6 where !link.isHittable { app.swipeUp() }
        XCTAssertTrue(link.waitForExistence(timeout: 5), "no \(label)")
        link.tap()
    }

    @MainActor
    func testSendAndClearTestNotification() {
        open("Notifications")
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
        open("Apps")
        snap("notification-apps")
    }

    /// Only with SET_BUTTONS=1: moves the top and middle buttons, set to built-in apps the watch lost, to the
    /// face actions, so every button does something.
    @MainActor
    func testSetButtonsToFaceActions() throws {
        try XCTSkipUnless(env["SET_BUTTONS"] == "1", "changes the user's buttons: set TEST_RUNNER_SET_BUTTONS=1")
        open("Buttons")
        let choices = [("Press", 0, "Second Time Zone on Hands"), ("Hold", 0, "Refresh Face"),
                       ("Press", 1, "Refresh Face"), ("Hold", 1, "Second Time Zone on Hands")]
        for (title, index, choice) in choices {
            let row = app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).element(boundBy: index)
            XCTAssertTrue(row.waitForExistence(timeout: 5), "no \(title) row \(index)")
            row.tap()
            let item = app.buttons[choice].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5), "no \(choice) in the menu")
            item.tap()
            sleep(1)
        }
        snap("buttons-set")
        sleep(8) // let the app send the new layout to the watch
    }

    @MainActor
    func testLookAtButtonsAndSecondZone() {
        open("Buttons")
        snap("buttons")
        app.swipeUp()
        snap("buttons-2")
        app.tabBars.buttons["Apps"].tap()
        open("Second Time Zone")
        snap("second-zone")
    }
}
