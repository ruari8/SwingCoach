import re
import sys
from pathlib import Path

root = Path(sys.argv[1])
KEY = "    @AppStorage(ExperimentalSettingKey.showsTempo) private var showsTempo = true\n"


def edit(path, pairs):
    p = root / path
    s = p.read_text()
    for old, new in pairs:
        assert s.count(old) >= 1, (path, old)
        s = s.replace(old, new, 1)
    p.write_text(s)


edit("SwingCoach/SettingsView.swift", [
    ('    static let coachDuringAuto = "coaching.coachDuringAuto"\n',
     '    static let coachDuringAuto = "coaching.coachDuringAuto"\n    static let showsTempo = "coaching.showsTempo"\n'),
    ("    @AppStorage(ExperimentalSettingKey.coachDuringAuto) private var coachDuringAuto = false\n",
     "    @AppStorage(ExperimentalSettingKey.coachDuringAuto) private var coachDuringAuto = false\n" + KEY),
    ('                Toggle("Measure swings while Auto records", isOn: $coachDuringAuto)',
     '                Toggle("Show tempo", isOn: $showsTempo)\n                    .accessibilityIdentifier("settings-show-tempo")\n'
     '                Toggle("Measure swings while Auto records", isOn: $coachDuringAuto)'),
])

p = root / "SwingCoach/SwingCoachingViews.swift"
s = p.read_text()
s = s.replace("                if !tempoTrend.samples.isEmpty {", "                if showsTempo, !tempoTrend.samples.isEmpty {", 1)
# Add the setting to the view that owns tempoTrend (the struct declared before its first use).
index = s.index("let tempoTrend = SwingTempoTrend.build")
start = s.rfind("struct ", 0, index)
brace = s.index("{\n", start) + 2
s = s[:brace] + KEY + s[brace:]
p.write_text(s)

edit("SwingCoach/SwingDetailView.swift", [
    ("                swingTempoSection\n", "                if showsTempo { swingTempoSection }\n"),
    ("struct SwingInfoView: View {\n", "struct SwingInfoView: View {\n" + KEY),
])
