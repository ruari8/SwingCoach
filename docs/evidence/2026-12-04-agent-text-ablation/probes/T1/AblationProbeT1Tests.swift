import XCTest
@testable import SwingCoach

/// Hidden probes for T1 (session tempo consistency). Not shown to replicates.
final class AblationProbeT1Tests: XCTestCase {
    private func tempo(_ ratio: Double, low: Bool = false) -> SwingTempo {
        SwingTempo(backswingMilliseconds: ratio * 250, downswingMilliseconds: 250,
                   isLowConfidence: low, takeawayStartClipTime: 0.5)
    }

    private func trend(_ ratios: [Double], low: Set<Int> = [], excluded: Set<Int> = []) -> SwingTempoTrend {
        SwingTempoTrend.build(from: ratios.enumerated().map { index, ratio in
            (id: UUID(), tempo: tempo(ratio, low: low.contains(index)), excluded: excluded.contains(index))
        })
    }

    func testP1_thresholdIsFive() {
        XCTAssertEqual(SwingTempoTrend.minimumConsistencySamples, 5)
    }

    func testP2_nilBelowThresholdAndPresentAtIt() {
        XCTAssertNil(trend([2.8, 3.0, 3.2, 2.9]).ratioSpread)
        XCTAssertNotNil(trend([2.8, 3.0, 3.2, 2.9, 3.1]).ratioSpread)
    }

    func testP3_identicalRatiosHaveNoSpread() {
        let spread = trend(Array(repeating: 3.0, count: 8)).ratioSpread
        XCTAssertNotNil(spread)
        XCTAssertEqual(spread ?? -1, 0, accuracy: 1e-9)
    }

    func testP4_lowConfidenceAndExcludedSwingsDoNotCount() {
        let base = trend([2.8, 3.0, 3.2, 2.9, 3.1, 3.0]).ratioSpread
        let noisy = trend([2.8, 9.0, 3.0, 3.2, 0.5, 2.9, 3.1, 3.0], low: [1], excluded: [4]).ratioSpread
        XCTAssertNotNil(base)
        XCTAssertEqual(base ?? -1, noisy ?? -2, accuracy: 1e-9)
    }

    func testP5_oneOddSwingDoesNotDominate() {
        let steady = [2.9, 3.0, 3.1, 2.95, 3.05, 3.0, 2.9, 3.1]
        guard let without = trend(steady).ratioSpread, let with = trend(steady + [6.0]).ratioSpread else {
            return XCTFail("expected a spread")
        }
        XCTAssertLessThan(with, 0.5)
        XCTAssertLessThanOrEqual(with, without * 2 + 0.1)
    }

    func testP6_widerSessionsReadLarger() {
        let deviations = [-0.2, -0.1, 0, 0.1, 0.2, -0.15, 0.15, 0.05]
        guard let narrow = trend(deviations.map { 3 + $0 }).ratioSpread,
              let wide = trend(deviations.map { 3 + 3 * $0 }).ratioSpread else { return XCTFail("expected a spread") }
        XCTAssertGreaterThan(wide, narrow)
    }

    func testP7_orderDoesNotMatter() {
        let ratios = [2.6, 3.4, 2.9, 3.1, 3.0, 2.7, 3.3]
        XCTAssertEqual(trend(ratios).ratioSpread ?? -1, trend(ratios.reversed()).ratioSpread ?? -2, accuracy: 1e-9)
        XCTAssertEqual(trend(ratios).ratioSpread ?? -1, trend(ratios.sorted()).ratioSpread ?? -2, accuracy: 1e-9)
    }

    func testP8_alwaysFiniteAndNonNegative() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<50 {
            let count = Int.random(in: 5...20, using: &generator)
            let ratios = (0..<count).map { _ in Double.random(in: 1.5...5, using: &generator) }
            let spread = trend(ratios).ratioSpread
            XCTAssertNotNil(spread)
            XCTAssertTrue(spread!.isFinite && spread! >= 0)
        }
    }

    func testP9_onlyTrendSamplesCountTowardTheThreshold() {
        let ratios = [2.8, 3.0, 3.2, 2.9, 3.1, 3.0, 2.95, 3.05, 2.85, 3.15]
        XCTAssertNil(trend(ratios, low: [0, 1, 2], excluded: [3, 4, 5]).ratioSpread)
    }
}
