import os
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PHONE = "iPhone   ruaris-iPhone.coredevice.local   CD21BEF7-8C46-5763-8024-1312A7C79D5F   {state}   iPhone 17 (iPhone18,1)"


def check(listing):
    """Runs `phone.sh check` against a fake xcrun that prints `listing` for `devicectl list devices`."""
    with tempfile.TemporaryDirectory() as bin_dir:
        fake = Path(bin_dir) / "xcrun"
        fake.write_text(f"#!/bin/bash\ncat <<'LIST'\n{listing}\nLIST\n")
        fake.chmod(fake.stat().st_mode | stat.S_IEXEC)
        env = {**os.environ, "PATH": f"{bin_dir}:/usr/bin:/bin"}
        return subprocess.run(["bash", str(ROOT / "scripts/phone.sh"), "check"], env=env,
                              capture_output=True, text=True).returncode


class PhoneCheckTests(unittest.TestCase):
    def test_only_a_connected_or_paired_available_phone_is_ready(self):
        self.assertEqual(check(PHONE.format(state="connected")), 0)
        self.assertEqual(check(PHONE.format(state="available (paired)")), 0)

    def test_an_unavailable_or_disconnected_phone_is_blocked(self):
        for state in ("unavailable", "disconnected", "available (unpaired)"):
            self.assertEqual(check(PHONE.format(state=state)), 3, state)

    def test_a_phone_that_is_not_listed_is_blocked(self):
        self.assertEqual(check("Name   Hostname   Identifier   State   Model"), 3)


if __name__ == "__main__":
    unittest.main()
