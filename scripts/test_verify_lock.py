import fcntl
import sys
import tempfile
import threading
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts/verification"))
import verify  # noqa: E402


class SimulatorTurnTests(unittest.TestCase):
    def test_a_second_run_waits_until_the_first_releases_the_simulator(self):
        with tempfile.TemporaryDirectory() as scratch:
            verify.SIMULATOR_LOCK = Path(scratch) / "verify-simulator.lock"
            verify.SIMULATOR_LOCK.touch()
            first = open(verify.SIMULATOR_LOCK, "w")
            fcntl.flock(first, fcntl.LOCK_EX)
            second = threading.Thread(target=verify.take_simulator_turn, daemon=True)
            second.start()
            second.join(0.3)
            self.assertTrue(second.is_alive(), "the second run started while the first held the Simulator")
            fcntl.flock(first, fcntl.LOCK_UN)
            first.close()
            second.join(5)
            self.assertFalse(second.is_alive(), "the second run never got its turn")
            verify.take_simulator_turn.handle.close()


if __name__ == "__main__":
    unittest.main()
