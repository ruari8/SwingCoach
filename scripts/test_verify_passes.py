import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts/verification"))
import passes  # noqa: E402
import routing  # noqa: E402


class EarlierPassTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name).resolve() / "clone"
        self.root.mkdir()
        self.git("init", "-q", "-b", "main")
        self.write(".gitignore", "SwingCoach/ReferenceSwings/*.mp4\nIgnored.swift\n")
        self.write("SwingCoach/LibraryView.swift", "a")
        self.write("docs/COACHING.md", "a")
        self.git("add", "-A")
        self.git("-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "start")

    def git(self, *args):
        subprocess.run(["git", "-C", str(self.root), *args], check=True, capture_output=True)

    def write(self, path, text):
        (self.root / path).parent.mkdir(parents=True, exist_ok=True)
        (self.root / path).write_text(text)

    def inputs(self, root=None, toolchain="Xcode 1"):
        return passes.fingerprint(root or self.root, toolchain)

    def update(self, passed=(), failed=()):
        passes.update(self.root, self.inputs(), passed, failed, "artifacts")

    def stands(self, area="library", **where):
        return passes.earlier_pass(where.get("root", self.root), area, self.inputs(**where)) is not None

    def test_a_pass_stands_only_while_everything_the_app_and_tests_read_is_the_same(self):
        self.update(passed=["library"])
        self.write("docs/COACHING.md", "b")
        self.assertTrue(self.stands())
        self.assertFalse(self.stands("review"), "never passed")
        self.assertFalse(self.stands(toolchain="Xcode 2"))
        for path in ("SwingCoach/Models/TrimTimecode.swift", "SwingCoach/Café.swift", "SwingCoachTests/ClipStorageTests.swift",
                     "SwingCoachUITests/New.swift", "SwingCoach.xcodeproj/project.pbxproj", "TestPlans/Unit.xctestplan",
                     "scripts/verification/verify.py", "SwingCoach/Ignored.swift", "SwingCoach/ReferenceSwings/ignored.mp4"):
            self.write(path, "new")
            self.assertFalse(self.stands(), path)
            (self.root / path).unlink()
            self.assertTrue(self.stands(), f"{path} undone")

    def test_a_failure_drops_the_earlier_pass_of_the_same_files(self):
        self.update(passed=["library", "review"])
        self.update(failed=["library"])
        self.assertFalse(self.stands())
        self.assertTrue(self.stands("review"))

    def test_another_worktree_of_the_clone_shares_the_pass(self):
        self.write("SwingCoach/ReferenceSwings/ignored.mp4", "video only the main checkout has")
        self.update(passed=["library"])
        other = self.root.parent / "other"
        self.git("worktree", "add", "-q", str(other))
        self.assertTrue(self.stands(root=other))

    def test_a_damaged_record_is_no_pass_and_can_be_written_again(self):
        record = self.root / ".git/swingcoach-verify-passes.json"
        for damaged in ('{"library": [{}]}', '{"library": 3}', "[]", "{"):
            record.write_text(damaged)
            self.assertFalse(self.stands(), damaged)
            self.update(passed=["library"])
            self.assertTrue(self.stands(), damaged)
        json.loads(record.read_text())

    def test_the_callers_staged_files_are_left_alone(self):
        self.write("new.swift", "x")
        self.inputs()
        status = subprocess.run(["git", "-C", str(self.root), "status", "--short"], capture_output=True, text=True).stdout
        self.assertEqual(status, "?? new.swift\n")

    def test_changed_paths_keeps_accents_and_spaces(self):
        self.write("SwingCoach/Café View.swift", "x")
        self.assertEqual(routing.changed_paths(self.root), ["SwingCoach/Café View.swift"])


if __name__ == "__main__":
    unittest.main()
