import XCTest

/// Hidden UI probes for T1. The `coaching` seed holds five confident full
/// swings in one session; `-ui-testing-coaching-short` makes the first a
/// short swing, which leaves four in the tempo trend.
final class AblationProbeT1UITests: XCTestCase {
    private func openSessionReview(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication.launched(seed: "coaching", ["-ui-testing-library"] + extra)
        XCTAssertTrue(app.buttons["Filter swings"].waitForExistence(timeout: 10))
        app.buttons["session-coaching-button"].firstMatch.tap()
        let trend = app.descendants(matching: .any)["session-tempo-trend"]
        for _ in 0..<6 where !trend.exists { app.swipeUp() }
        XCTAssertTrue(trend.waitForExistence(timeout: 5), "tempo card missing")
        return app
    }

    func testU1_consistencyShowsWithFiveConfidentSwings() {
        let app = openSessionReview()
        let read = app.descendants(matching: .any)["session-tempo-consistency"]
        for _ in 0..<4 where !read.exists { app.swipeUp() }
        XCTAssertTrue(read.waitForExistence(timeout: 5))
    }

    func testU2_consistencyHiddenWithFourConfidentSwings() {
        let app = openSessionReview(["-ui-testing-coaching-short"])
        sleep(2)
        XCTAssertFalse(app.descendants(matching: .any)["session-tempo-consistency"].exists)
    }
}
