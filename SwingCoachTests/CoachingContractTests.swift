//
//  CoachingContractTests.swift
//  SwingCoachTests
//
//  Rules that used to live only in docs: how levels map to what the golfer
//  sees, that guides are never judged, that club readings need the clip, and
//  that stored reports are re-scored when the metric maths changes.
//

import XCTest
@testable import SwingCoach

final class CoachingContractTests: XCTestCase {
    func testLevelsMapToOneSeverityWithDistinctWordsAndShapes() {
        XCTAssertEqual(CoachingSeverity(level: 0), .inZone)
        for level in 1..<CoachingSeverity.wellOutFrom {
            XCTAssertEqual(CoachingSeverity(level: level), .littleOut)
            XCTAssertEqual(CoachingSeverity(level: -level), .littleOut)
        }
        for level in CoachingSeverity.wellOutFrom...10 {
            XCTAssertEqual(CoachingSeverity(level: level), .wellOut)
            XCTAssertEqual(CoachingSeverity(level: -level), .wellOut)
        }
        let all: [CoachingSeverity] = [.inZone, .littleOut, .wellOut]
        XCTAssertEqual(Set(all.map(\.word)).count, 3)
        // Amber and red differ by shape, not only colour; in zone is a tick.
        XCTAssertNil(CoachingSeverity.inZone.markSymbol)
        XCTAssertNotNil(CoachingSeverity.littleOut.markSymbol)
        XCTAssertNotEqual(CoachingSeverity.littleOut.markSymbol, CoachingSeverity.wellOut.markSymbol)
    }

    func testEveryGuideIsDrawnButNeverJudged() {
        let guides = CoachingMetricDefinition.all.filter { !$0.scored }
        XCTAssertFalse(guides.isEmpty)
        for guide in guides {
            XCTAssertEqual(guide.weight, 0, "\(guide.id)")
            for value in [-1e6, guide.zone.lowerBound - 50 * guide.step, guide.zone.upperBound + 50 * guide.step, 1e6] {
                XCTAssertEqual(guide.level(for: value), 0, "\(guide.id) at \(value)")
                XCTAssertTrue(guide.isBelievable(value), "\(guide.id) at \(value)")
            }
            XCTAssertNil(guide.finding(forLevel: guide.level(for: 1e6)))
        }
    }

    func testEveryJudgedMetricCanBeOutOnBothSidesAndSaysWhatHappened() {
        for metric in CoachingMetricDefinition.all where metric.scored {
            XCTAssertGreaterThan(metric.weight, 0, "\(metric.id)")
            XCTAssertGreaterThan(metric.step, 0, "\(metric.id)")
            XCTAssertLessThan(metric.level(for: metric.zone.lowerBound - metric.step), 0, "\(metric.id)")
            XCTAssertGreaterThan(metric.level(for: metric.zone.upperBound + metric.step), 0, "\(metric.id)")
            XCTAssertFalse(metric.below.isEmpty || metric.above.isEmpty, "\(metric.id)")
        }
    }

    func testClubReadingsAreTheOnesThatNeedTheClip() {
        for metric in CoachingMetricDefinition.all {
            XCTAssertEqual(metric.needsClip, metric.dependsOnCamera, "\(metric.id)")
        }
    }

    /// Stored reports carry `SwingCoachingReport.currentVersion` and are
    /// re-scored when it changes. Changing a zone, step, weight or what is
    /// judged without bumping it would leave old swings judged by old maths.
    func testMetricMathsChangesBumpTheReportVersion() {
        let canonical = CoachingMetricDefinition.all.map { metric in
            "\(metric.id)|\(metric.position)|\(metric.zone.lowerBound)...\(metric.zone.upperBound)"
                + "|\(metric.step)|\(metric.weight)|\(metric.scored)|\(metric.dependsOnCamera)"
        }.joined(separator: ";")
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in canonical.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        let pinned: [Int: String] = [12: "150108fcd26f9c5c"]
        XCTAssertEqual(
            pinned[SwingCoachingReport.currentVersion], String(hash, radix: 16),
            "Metric definitions changed. Bump SwingCoachingReport.currentVersion and pin this fingerprint for it."
        )
    }
}
