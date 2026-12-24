import XCTest
@testable import SwingCoach

/// Spoken recaps, the offline lessons and the three-swing practice set.
final class RangeCoachingTests: XCTestCase {
    private func result(_ id: CoachingMetricID, level: Int, confidence: Double = 0.9) -> CoachingMetricResult {
        let definition = CoachingMetricDefinition.definition(id)
        return CoachingMetricResult(id: id, position: definition.position, clipTime: 0, value: 0, level: level,
                                    confidence: confidence, drawings: [])
    }

    private func report(_ results: [CoachingMetricResult]) -> SwingCoachingReport {
        SwingCoachingReport(rightHanded: true, metrics: results, unavailable: [])
    }

    func testPracticeCountsOnlyFreshReadableRepsOnLockedMetric() throws {
        let focus = report([result(.handDepthTop, level: -3)])
        let theme = try XCTUnwrap(CoachingFeedback.themes(in: Array(repeating: focus, count: 4)).first)
        let old = UUID(), first = UUID()
        var set = RangePractice(theme: theme, baseline: [old])
        set.record(old, report: focus)
        set.record(UUID(), report: nil)
        set.record(UUID(), report: report([result(.leadArmTop, level: 0)]))
        var moved = focus
        moved.cameraMoved = true
        set.record(UUID(), report: moved)
        XCTAssertEqual(set.skipped, "Camera moved")
        XCTAssertTrue(set.reps.isEmpty)
        set.record(first, report: focus)
        set.record(first, report: focus)
        XCTAssertNil(set.skipped)
        set.record(UUID(), report: report([result(.handDepthTop, level: 0)]))
        XCTAssertFalse(set.complete)
        set.record(UUID(), report: report([result(.handDepthTop, level: 3)]))
        set.record(UUID(), report: focus)
        XCTAssertTrue(set.complete)
        XCTAssertEqual(set.inZone, 1)
        XCTAssertEqual(set.reps.map { $0.label(direction: theme.direction) }, ["Same side", "In zone", "Other side"])
    }

    @MainActor
    func testSilencingDuringAnotherSaveKeepsThePendingRepButLeavingAutoDropsIt() async throws {
        let coach = RangeCoach()
        let sample = report([result(.handDepthTop, level: -3)])
        let theme = try XCTUnwrap(CoachingFeedback.themes(in: Array(repeating: sample, count: 4)).first)
        func swing() -> SavedSwing {
            SavedSwing(id: UUID(), photoAssetID: "", vantage: .dtl, duration: 4, createdAt: Date(), notes: nil)
        }
        var swings = [swing()]
        coach.start(theme, swings: swings)
        swings.append(swing())
        coach.saved(swings)
        coach.hush()
        coach.read(swings, latest: sample, cadence: .everySwing, voice: false, recapIDs: nil)
        XCTAssertEqual(coach.practice?.reps.map(\.id), [swings[1].id])
        swings.append(swing())
        coach.saved(swings)
        coach.stop()
        coach.read(swings, latest: sample, cadence: .everySwing, voice: false, recapIDs: nil)
        XCTAssertEqual(coach.practice?.reps.count, 1)
        coach.saved([swing()])
        XCTAssertNil(coach.practice)
        coach.reset()
    }

    @MainActor
    func testPracticeStopsAndClubChecksCannotStartALiveSet() async throws {
        let coach = RangeCoach()
        for metric in [CoachingMetricID.transition, .headHeightImpact] {
            let sample = report([result(metric, level: 3)])
            let theme = try XCTUnwrap(CoachingFeedback.themes(in: Array(repeating: sample, count: 4)).first)
            XCTAssertFalse(RangeDrill(theme).source.isEmpty)
            coach.start(theme, swings: [])
            XCTAssertEqual(coach.practice != nil, metric == .headHeightImpact)
        }
        coach.stop()
        XCTAssertEqual(coach.practice?.stopped, true)
        coach.reset()
        XCTAssertNil(coach.practice)
    }

    @MainActor
    func testNinetySwingsNeedNoRequestsUntilAskedAndReuseOneLesson() async throws {
        final class Counter: RangeExplaining {
            var calls = 0
            func words(for lesson: RangeLesson) async throws -> RangeWords {
                calls += 1
                return lesson.local
            }
        }
        let provider = Counter()
        let explainer = RangeExplainer(provider: provider)
        let lesson = try XCTUnwrap(RangeLesson.all[.headHeightImpact])
        for _ in 0..<90 { _ = explainer.snapshot(lesson) }
        XCTAssertEqual(provider.calls, 0)
        for _ in 0..<90 { await explainer.request(lesson) }
        XCTAssertEqual(provider.calls, 1)
    }

    @MainActor
    func testEveryDrawingHasAnOfflineLessonAndBridgeFailureKeepsIt() async throws {
        struct Unavailable: RangeExplaining {
            func words(for lesson: RangeLesson) async throws -> RangeWords { throw URLError(.notConnectedToInternet) }
        }
        let explainer = RangeExplainer(provider: Unavailable())
        for metric in CoachingMetricID.allCases {
            let lesson = try XCTUnwrap(RangeLesson.all[metric])
            XCTAssertFalse(lesson.source.isEmpty)
            await explainer.request(lesson)
            XCTAssertEqual(explainer.snapshot(lesson), lesson.local)
            XCTAssertFalse(lesson.local.why.isEmpty)
        }
    }
}
