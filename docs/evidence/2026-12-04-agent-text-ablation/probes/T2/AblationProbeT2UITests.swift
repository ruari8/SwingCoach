import XCTest

/// Hidden UI probes for T2 (a setting that hides tempo).
final class AblationProbeT2UITests: XCTestCase {
    private func settingsToggle(_ app: XCUIApplication) -> XCUIElement {
        XCTAssertTrue(app.buttons["Filter swings"].waitForExistence(timeout: 10))
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        let toggle = app.switches["settings-show-tempo"]
        for _ in 0..<8 where !(toggle.exists && toggle.isHittable) { app.swipeUp() }
        XCTAssertTrue(toggle.exists, "no settings-show-tempo switch")
        return toggle
    }

    private func swingInfo(_ app: XCUIApplication) {
        app.openLibraryCard("Coaching DTL", sessionCard: true)
        XCTAssertTrue(app.staticTexts["coaching-step-title"].waitForExistence(timeout: 5))
        app.showPlayerTools()
        app.buttons["Show swing metadata"].tap()
        XCTAssertTrue(app.navigationBars["Swing Info"].waitForExistence(timeout: 5))
    }

    private func sessionReview(_ app: XCUIApplication) {
        XCTAssertTrue(app.buttons["Filter swings"].waitForExistence(timeout: 10))
        app.buttons["session-coaching-button"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["session-theme-steepTransition-transition-1"].waitForExistence(timeout: 5))
        for _ in 0..<6 { app.swipeUp() }
    }

    private func tempoShown(_ app: XCUIApplication, _ id: String, wait: TimeInterval) -> Bool {
        app.descendants(matching: .any)[id].waitForExistence(timeout: wait)
    }

    func testU1_settingExistsAndDefaultsOn() {
        let app = XCUIApplication.launched(seed: "coaching", ["-ui-testing-library"])
        XCTAssertEqual(settingsToggle(app).value as? String, "1")
    }

    func testU2_offHidesTempoInSwingInfo() {
        let app = XCUIApplication.launched(seed: "coaching", ["-ui-testing-library", "-coaching.showsTempo", "NO"])
        swingInfo(app)
        XCTAssertFalse(tempoShown(app, "swing-tempo-ratio", wait: 3))
        XCTAssertFalse(app.descendants(matching: .any)["swing-tempo-backswing"].exists)
    }

    func testU3_offHidesTempoInSessionReview() {
        let app = XCUIApplication.launched(seed: "coaching", ["-ui-testing-library", "-coaching.showsTempo", "NO"])
        sessionReview(app)
        XCTAssertFalse(tempoShown(app, "session-tempo-trend", wait: 3))
    }

    func testU4_defaultStillShowsTempo() {
        let app = XCUIApplication.launched(seed: "coaching", ["-ui-testing-library"])
        sessionReview(app)
        XCTAssertTrue(tempoShown(app, "session-tempo-trend", wait: 5))
        let review = XCUIApplication.launched(seed: "coaching", ["-ui-testing-library"])
        swingInfo(review)
        XCTAssertTrue(tempoShown(review, "swing-tempo-ratio", wait: 5))
    }

    func testU5_turningItOffInSettingsHidesTempoAtOnce() {
        let app = XCUIApplication.launched(seed: "coaching", ["-ui-testing-library"])
        let toggle = settingsToggle(app)
        let expected = "0"
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in toggle.value as? String == expected },
                                                object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        app.buttons["Done"].tap()
        sessionReview(app)
        XCTAssertFalse(tempoShown(app, "session-tempo-trend", wait: 3))
    }
}
