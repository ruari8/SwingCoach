//
//  LibraryCoachingViews.swift
//  SwingCoach
//
//  Coaching in the Library: a session's result under its header, and the
//  verdict badge on a tile. Both use the badge, the words and the numbers
//  of the session review and the player.
//

import SwiftUI

extension CoachingLevelBadge {
    /// A swing's verdict as its badge: the finding's level, a tick for a
    /// good swing, a dash for one that isn't judged.
    init(_ verdict: CoachingVerdict, size: CGFloat) {
        self.init(level: verdict.level, neutral: !verdict.isJudged, size: size)
    }
}

/// A session at a glance, under its header: what kept happening, how many
/// swings were good, and every swing as a bar. Opens the review.
struct SessionResultRow: View {
    let summary: CoachingSessionSummary
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    if let theme = summary.themes.first {
                        CoachingLevelBadge(level: theme.medianLevel, size: 22)
                        Text(theme.text)
                            .font(.appLabel)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    } else {
                        Text("Nothing kept repeating")
                            .font(.appLabel)
                            .foregroundStyle(.primary)
                    }
                    Spacer(minLength: 8)
                    if let good = summary.goodCount {
                        Text(good)
                            .font(.appCaption.monospacedDigit())
                            .foregroundStyle(Color.helpText)
                            .fixedSize()
                    }
                }
                SessionSwingBars(verdicts: summary.swings.compactMap(\.verdict))
                    .frame(height: SessionSwingBars.height)
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([summary.themes.first?.text ?? "Nothing kept repeating",
                             summary.goodCount.map { "\($0)" }].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint("Opens the session's coaching")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("session-result")
    }
}

/// A session's swings as bars in the order hit, taller the further out, so
/// a run of good swings or a fault setting in shows without the colours.
struct SessionSwingBars: View {
    let verdicts: [CoachingVerdict]

    static let height: CGFloat = 16
    private static let widest: CGFloat = 10
    private static let gap: CGFloat = 2

    var body: some View {
        Canvas { context, size in
            guard !verdicts.isEmpty else { return }
            let pitch = min((size.width + Self.gap) / CGFloat(verdicts.count), Self.widest + Self.gap)
            // The gap closes before the bars get too thin to see.
            let gap = min(Self.gap, pitch * 0.3)
            for (index, verdict) in verdicts.enumerated() {
                let share = Self.share(verdict)
                let bar = CGRect(x: CGFloat(index) * pitch, y: size.height * (1 - share),
                                 width: pitch - gap, height: size.height * share)
                context.fill(Path(roundedRect: bar, cornerRadius: min(1.5, bar.width / 2)),
                             with: .color(verdict.isJudged ? .coachingLevel(verdict.level) : .notJudged.opacity(0.5)))
            }
        }
        .accessibilityHidden(true)
    }

    private static func share(_ verdict: CoachingVerdict) -> CGFloat {
        guard verdict.isJudged else { return 0.2 }
        return switch CoachingSeverity(level: verdict.level) {
        case .inZone: 0.35
        case .littleOut: 0.65
        case .wellOut: 1
        }
    }
}
