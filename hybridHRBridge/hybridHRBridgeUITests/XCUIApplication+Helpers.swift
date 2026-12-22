import XCTest

extension XCUIApplication {
    /// Taps the first list row whose label starts with one of `labels` (not the tab bar's buttons), scrolling
    /// down to it if needed.
    func openRow(_ labels: String...) {
        let row = collectionViews.buttons.matching(NSCompoundPredicate(orPredicateWithSubpredicates:
            labels.map { NSPredicate(format: "label BEGINSWITH %@", $0) })).firstMatch
        // A row under the floating tab bar still counts as hittable, but a tap there switches tabs.
        let tabBarTop = tabBars.firstMatch.frame.minY
        func inReach() -> Bool { row.exists && row.isHittable && row.frame.maxY < tabBarTop }
        for _ in 0..<12 where !inReach() { scrollDown() }
        XCTAssertTrue(inReach(), "no \(labels.joined(separator: " or "))")
        row.tap()
    }

    /// Saves a screenshot to TOUR_DIR (TEST_RUNNER_TOUR_DIR=<dir> on xcodebuild), if set.
    func snap(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["TOUR_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    /// A short drag that stops where it is let go; `swipeUp` coasts and can carry the list past a row.
    func scrollDown() {
        let window = windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)),
                   withVelocity: .default, thenHoldForDuration: 0.1)
    }
}
