import XCTest

/// Smoke test of the full app against the in-app simulated watch (Demo Mode).
final class hybridHRBridgeUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testDemoModeConnectsAndShowsApps() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-demoMode", "YES"]
        app.launch()

        XCTAssertTrue(app.staticTexts["Connected"].waitForExistence(timeout: 20))
        app.tabBars.buttons["Apps"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Default Watchface'")).firstMatch.waitForExistence(timeout: 10))
        app.tabBars.buttons["Activity"].tap()
        XCTAssertTrue(app.navigationBars["Activity"].waitForExistence(timeout: 5))
    }
}
