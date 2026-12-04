import re
import subprocess
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts/verification"))
import routing  # noqa: E402


class RoutingTests(unittest.TestCase):
    def route(self, *paths, tests=None):
        return routing.route(list(paths), tests or {})

    def test_docs_only_change_runs_lint_and_nothing_on_the_simulator(self):
        areas, _, unrouted = self.route("docs/COACHING.md", "AGENTS.md", ".agents/skills/x/SKILL.md")
        self.assertEqual(areas, ["lint"])
        self.assertEqual(unrouted, [])

    def test_coaching_model_routes_to_coaching_and_says_what_a_phone_must_prove(self):
        areas, notes, _ = self.route("SwingCoach/Models/Coaching/CoachingMetrics.swift")
        self.assertEqual(areas, ["coaching"])
        self.assertTrue(any("phone" in n for n in notes))

    def test_shared_model_reaches_every_default_area(self):
        areas, _, _ = self.route("SwingCoach/Models/SwingLibrary.swift")
        self.assertEqual(areas, routing.ALL)

    def test_settings_view_routes_to_capture(self):
        self.assertIn("capture", self.route("SwingCoach/SettingsView.swift")[0])

    def test_ui_test_file_routes_to_the_area_that_runs_it(self):
        areas, _, _ = self.route("SwingCoachUITests/TrimReviewUITests.swift",
                                 tests={"TrimReviewUITests": {"trim"}})
        self.assertEqual(areas, ["trim"])

    def test_unknown_app_file_falls_back_and_is_reported_unrouted(self):
        areas, notes, unrouted = self.route("SwingCoach/SomethingNew.swift")
        self.assertEqual(areas, ["smoke", "unit"])
        self.assertEqual(unrouted, ["SwingCoach/SomethingNew.swift"])
        self.assertTrue(any("XCUITest" in n for n in notes))

    def test_every_file_named_in_a_rule_exists(self):
        # A renamed file would otherwise silently drop out of routing.
        tracked = subprocess.run(["git", "-C", str(ROOT), "ls-files"], capture_output=True, text=True).stdout.split()
        for pattern, _, _ in routing.RULES:
            for group in re.findall(r"\^(SwingCoach/(?:Models/)?)\(([\w|]+)\)\\\.swift", pattern):
                folder, names = group
                for name in names.split("|"):
                    self.assertIn(f"{folder}{name}.swift", tracked, f"rule names a missing file: {name}")

    def test_every_test_class_in_the_verify_areas_exists(self):
        sys.argv = ["verify"]
        import verify
        mapping = routing.areas_by_test_class(verify.AREAS)
        sources = " ".join(p.read_text() for d in ("SwingCoachTests", "SwingCoachUITests")
                           for p in (ROOT / d).rglob("*.swift"))
        for test_class in mapping:
            self.assertRegex(sources, rf"class {test_class}\b")


if __name__ == "__main__":
    unittest.main()
