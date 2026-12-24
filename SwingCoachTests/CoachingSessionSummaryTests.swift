import XCTest
@testable import SwingCoach

/// The one value the Library's session header, its tiles and the session
/// review read.
@MainActor
final class CoachingSessionSummaryTests: XCTestCase {
    private func swing(_ minutes: Double) -> SavedSwing {
        SavedSwing(id: UUID(), photoAssetID: "", vantage: .dtl, duration: 3,
                   createdAt: Date(timeIntervalSinceReferenceDate: 800_000_000 + minutes * 60), notes: nil, isFavorite: false)
    }

    private func report(_ level: Int) -> SwingCoachingReport {
        let definition = CoachingMetricDefinition.definition(.hipDepthImpact)
        return SwingCoachingReport(rightHanded: true, metrics: [
            CoachingMetricResult(id: .hipDepthImpact, position: definition.position, clipTime: 0, value: 0,
                                 level: level, confidence: 0.9, drawings: []),
        ], unavailable: [])
    }

    func testSwingsAreNumberedInTheOrderHitWhateverOrderTheyCome() {
        let swings = [swing(0), swing(1), swing(2)]
        let summary = CoachingSessionSummary([swings[2], swings[0], swings[1]], isCoachable: { _ in true }, reports: [:])
        XCTAssertEqual(summary.swings.map(\.id), swings.map(\.id))
        XCTAssertEqual(summary.swings.map(\.number), [1, 2, 3])
        XCTAssertNil(summary.goodCount, "nothing has been judged")
    }

    func testCountsAndThemesAreTheCoachs() {
        let swings = (0..<8).map { swing(Double($0)) }
        let levels = [0, 6, 6, 0, 6, 6, 6, 0]
        let reports = Dictionary(uniqueKeysWithValues: zip(swings, levels).map { ($0.id, report($1)) })
        let summary = CoachingSessionSummary(swings, isCoachable: { _ in true }, reports: reports)
        let inOrder = swings.map { reports[$0.id] }
        XCTAssertEqual(summary.swings.map(\.verdict), CoachingFeedback.placedVerdicts(inOrder))
        XCTAssertEqual(summary.themes, CoachingFeedback.themes(in: inOrder.compactMap { $0 }))
        XCTAssertEqual(summary.judged, 8)
        XCTAssertEqual(summary.good, 3)
        XCTAssertEqual(summary.goodCount, "3 of 8 good")
    }

    func testASwingThatCannotBeCoachedKeepsItsNumberAndHasNoVerdict() {
        let swings = [swing(0), swing(1), swing(2)]
        let summary = CoachingSessionSummary(swings, isCoachable: { $0.id != swings[1].id },
                                             reports: [swings[0].id: report(0), swings[2].id: report(6)])
        XCTAssertNil(summary.swing(swings[1].id)?.verdict)
        XCTAssertEqual(summary.swing(swings[2].id)?.number, 3)
        XCTAssertEqual(summary.goodCount, "1 of 2 good")
    }

    /// Filtered to one side, a session can end on the same swing as the
    /// whole session and still be a different one.
    func testAFilteredSessionDoesNotGetTheWholeSessionsNumbers() async throws {
        let faceOn = SavedSwing(id: UUID(), photoAssetID: "", vantage: .faceOn, duration: 3,
                                createdAt: Date(timeIntervalSinceReferenceDate: 800_000_000), notes: nil)
        var downTheLine = SavedSwing(id: UUID(), photoAssetID: "", vantage: .dtl, duration: 3,
                                     createdAt: faceOn.createdAt.addingTimeInterval(60), notes: nil, sourceTimeScale: 8)
        downTheLine.swingPositions = SwingPositions(model: SwingPositions.currentModel, positions: (1...10).map {
            SwingPosition(number: $0, clipTime: Double($0) * 0.2, confidence: 0.9)
        })
        let store = SwingCoachingStore.shared
        defer { store.removeCoaching(for: [downTheLine.id]) }
        try JSONEncoder().encode(report(0)).write(to: AppDataRoot.support
            .appendingPathComponent("SwingCoaching/\(downTheLine.id.uuidString).report.json"))
        await store.loadReports(for: [downTheLine])

        let whole = try XCTUnwrap(SwingSession.group([faceOn, downTheLine]).first)
        let filtered = try XCTUnwrap(SwingSession.group([downTheLine]).first)
        XCTAssertEqual(whole.id, filtered.id)
        XCTAssertEqual(store.summary(of: whole)?.swing(downTheLine.id)?.number, 2)
        XCTAssertEqual(store.summary(of: filtered)?.swing(downTheLine.id)?.number, 1)
        XCTAssertEqual(store.summary(of: whole)?.swing(downTheLine.id)?.number, 2)
    }

    func testABadgeShowsTheFindingsLevel() {
        let far = CoachingFeedback.verdict(for: report(6))
        XCTAssertEqual(far.level, 6)
        XCTAssertFalse(far.isGood)
        XCTAssertEqual(CoachingFeedback.verdict(for: report(0)).level, 0)
        XCTAssertTrue(CoachingFeedback.verdict(for: report(0)).isGood)
    }
}
