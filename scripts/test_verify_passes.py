import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts/verification"))
import passes  # noqa: E402

TESTS = {"SwingCoachingUITests": {"coaching"}}


class EarlierPassTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name) / "clone"
        self.root.mkdir()
        self.git("init", "-q")
        self.write("SwingCoach/LibraryView.swift", "a")
        self.write("docs/COACHING.md", "a")
        self.git("add", "-A")
        self.git("-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "start")

    def git(self, *args):
        subprocess.run(["git", "-C", str(self.root), *args], check=True, capture_output=True)

    def write(self, path, text):
        (self.root / path).parent.mkdir(parents=True, exist_ok=True)
        (self.root / path).write_text(text)

    def passed(self, area, toolchain="Xcode 1"):
        passes.record(self.root, area, passes.snapshot(self.root), toolchain, "artifacts", TESTS)

    def stands(self, area, toolchain="Xcode 1"):
        return passes.earlier_pass(self.root, area, passes.snapshot(self.root), toolchain, TESTS) is not None

    def test_a_pass_stands_until_a_file_the_area_observes_changes(self):
        self.passed("library")
        self.passed("coaching")
        self.write("docs/COACHING.md", "b")
        self.assertTrue(self.stands("library"))
        self.write("SwingCoach/LibraryView.swift", "b")  # uncommitted
        self.assertFalse(self.stands("library"))
        self.assertTrue(self.stands("coaching"), "no rule routes LibraryView.swift to coaching")

    def test_undoing_the_change_makes_the_pass_stand_again(self):
        self.passed("library")
        self.write("SwingCoach/LibraryView.swift", "b")
        self.write("SwingCoach/LibraryView.swift", "a")
        self.assertTrue(self.stands("library"))

    def test_an_area_that_never_passed_does_not_stand(self):
        self.passed("library")
        self.assertFalse(self.stands("review"))

    def test_unrouted_code_runner_changes_and_a_new_xcode_void_every_pass(self):
        for path in ("SwingCoach/SomethingNew.swift", "scripts/verification/verify.py"):
            self.passed("library")
            self.write(path, "new")
            self.assertFalse(self.stands("library"), path)
        self.passed("library")
        self.assertFalse(self.stands("library", toolchain="Xcode 2"))

    def test_a_file_edited_during_the_run_is_not_recorded_as_verified(self):
        before = passes.snapshot(self.root)
        self.write("SwingCoach/LibraryView.swift", "edited while tests ran")
        passes.record(self.root, "library", before, "Xcode 1", "artifacts", TESTS)
        self.assertFalse(self.stands("library"))

    def test_another_worktree_of_the_clone_shares_the_pass(self):
        self.passed("library")
        other = self.root.parent / "other"
        self.git("worktree", "add", "-q", str(other))
        tree = passes.snapshot(other)
        self.assertIsNotNone(passes.earlier_pass(other, "library", tree, "Xcode 1", TESTS))

    def test_the_callers_staged_files_are_left_alone(self):
        self.write("new.swift", "x")
        passes.snapshot(self.root)
        status = subprocess.run(["git", "-C", str(self.root), "status", "--short"], capture_output=True, text=True).stdout
        self.assertEqual(status, "?? new.swift\n")


if __name__ == "__main__":
    unittest.main()
