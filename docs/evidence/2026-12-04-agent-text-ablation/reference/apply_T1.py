import sys
from pathlib import Path
root = Path(sys.argv[1])
p = root / "SwingCoach/Models/SwingPositions/SwingTempo.swift"; s = p.read_text()
s = s.replace("""    static let downswingShiftThresholdMs = 40.0
""", """    static let downswingShiftThresholdMs = 40.0
    /// Samples needed before the session's ratio spread means anything.
    static let minimumConsistencySamples = 5

    /// Median absolute deviation of the ratios from their median: one odd swing barely moves it.
    var ratioSpread: Double? {
        guard samples.count >= Self.minimumConsistencySamples else { return nil }
        let ratios = samples.map(\\.tempo.ratio)
        guard let middle = Self.median(ratios) else { return nil }
        return Self.median(ratios.map { abs($0 - middle) })
    }
""")
p.write_text(s)
p = root / "SwingCoach/SwingCoachingViews.swift"; s = p.read_text()
s = s.replace("""                        tempoTrendCard(tempoTrend)
""", """                        tempoTrendCard(tempoTrend)
                        if let spread = tempoTrend.ratioSpread {
                            Text(String(format: "Ratio varied by about ±%.1f", spread))
                                .font(.appCaption)
                                .foregroundStyle(Color.helpText)
                                .accessibilityIdentifier("session-tempo-consistency")
                        }
""")
p.write_text(s)
