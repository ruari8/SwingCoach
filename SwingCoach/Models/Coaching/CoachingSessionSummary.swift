import Foundation

/// What a session's coaching came to: each swing's verdict, how many were
/// good and what kept happening. The Library's session header, its tiles
/// and the session review all read this one value, so they always agree.
struct CoachingSessionSummary: Equatable {
    struct Swing: Equatable, Identifiable {
        let id: UUID
        /// Its place in the session, oldest first: the number it goes by on
        /// its tile, in the player and in the review.
        let number: Int
        /// Nil for a swing that can't be coached, or hasn't been yet.
        let verdict: CoachingVerdict?
    }

    /// Every swing of the session, oldest first.
    let swings: [Swing]
    /// Strongest first; the first is where to start.
    let themes: [CoachingTheme]
    /// Swings read and judged, and those the coach had nothing to say about.
    let judged: Int
    let good: Int

    /// `reports` holds the reports there are; a coachable swing missing
    /// from it hasn't been read yet.
    init(_ session: [SavedSwing], isCoachable: (SavedSwing) -> Bool, reports: [UUID: SwingCoachingReport]) {
        let ordered = session.sorted { $0.createdAt < $1.createdAt }
        let coachable = ordered.filter(isCoachable)
        let coached = coachable.map { reports[$0.id] }
        var verdicts: [UUID: CoachingVerdict] = [:]
        for (swing, verdict) in zip(coachable, CoachingFeedback.placedVerdicts(coached)) { verdicts[swing.id] = verdict }
        swings = ordered.enumerated().map { Swing(id: $1.id, number: $0 + 1, verdict: verdicts[$1.id]) }
        themes = CoachingFeedback.themes(in: coached.compactMap { $0 })
        judged = verdicts.values.filter(\.isJudged).count
        good = verdicts.values.filter(\.isGood).count
    }

    func swing(_ id: UUID) -> Swing? { swings.first { $0.id == id } }

    /// "24 of 48 good"; nil before a swing has been judged.
    var goodCount: String? { judged > 0 ? "\(good) of \(judged) good" : nil }
}

extension CoachingVerdict {
    var isJudged: Bool {
        if case .notJudged = self { return false }
        return true
    }

    /// Good, or better on the session's theme: nothing to work on.
    var isGood: Bool { self == .good || { if case .better = self { true } else { false } }() }

    /// The level its badge shows: the finding's, or in zone.
    var level: Int {
        if case .focus(let finding) = self { return finding.level }
        return 0
    }
}
