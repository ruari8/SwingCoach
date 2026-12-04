import subprocess
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


class LintRepoTests(unittest.TestCase):
    def test_repo_is_clean(self):
        result = subprocess.run([sys.executable, str(ROOT / "scripts/lint_repo.py")], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout)


if __name__ == "__main__":
    unittest.main()
