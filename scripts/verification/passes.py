"""Remembers what each app area last passed on, so `changed` can skip an area whose
result can't have changed.

A pass counts only while everything the app build and its tests read is identical:
the app, both test targets, the Xcode project, the test plans, this runner, the
files there that git ignores, and the toolchain. Which area sees which file is not
guessed: any app edit reruns every routed area. Shared by every worktree of the clone.
"""
import hashlib
import json
import os
import subprocess
import tempfile
import time
from pathlib import Path

KEEP = 20  # passes remembered per area
INPUTS = ("SwingCoach", "SwingCoachTests", "SwingCoachUITests", "SwingCoach.xcodeproj", "TestPlans",
          "scripts/verify.sh", "scripts/verification")
VIDEOS = "SwingCoach/ReferenceSwings"


def git(root, *args, env=None):
    return subprocess.run(["git", "-C", str(root), *args], capture_output=True, text=True, check=True, env=env).stdout


def common_dir(root):
    return Path(git(root, "rev-parse", "--path-format=absolute", "--git-common-dir").strip())


def fingerprint(root, toolchain):
    """A hash of everything the app areas read, uncommitted and untracked files included.
    None when it can't be worked out, which never matches a pass."""
    try:
        with tempfile.TemporaryDirectory() as scratch:
            # A scratch index, so the caller's staged files are left alone.
            env = {**os.environ, "GIT_INDEX_FILE": str(Path(scratch) / "index")}
            git(root, "read-tree", "HEAD", env=env)
            git(root, "add", "-A", env=env)
            files = git(root, "ls-tree", "-z", git(root, "write-tree", env=env).strip(), "--", *INPUTS)
        # Xcode builds every file in the app and test folders, ignored by git or not.
        ignored = git(root, "ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--", *INPUTS[:3])
        ignored = {name: hashlib.sha256((Path(root) / name).read_bytes()).hexdigest() for name in ignored.split("\0")
                   if name and not name.endswith(".DS_Store") and not (name.startswith(VIDEOS) and name.endswith(".mp4"))}
        # A worktree gets links to the main checkout's videos when it runs, so count those from the start.
        videos = {}
        for checkout in (common_dir(root).parent, Path(root)):
            for video in (checkout / VIDEOS).glob("*.mp4"):
                videos[video.name] = [video.stat().st_size, video.stat().st_mtime_ns]
        return hashlib.sha256(json.dumps([files, ignored, videos, toolchain], sort_keys=True).encode()).hexdigest()
    except (OSError, ValueError, subprocess.SubprocessError):
        return None


def load(root):
    """Saved passes by area. Anything unreadable counts as no pass."""
    try:
        saved = json.loads((common_dir(root) / "swingcoach-verify-passes.json").read_text())
        return {area: [e for e in entries if all(isinstance(e.get(k), str) for k in ("inputs", "at", "artifacts"))]
                for area, entries in saved.items()}
    except (OSError, ValueError, AttributeError, TypeError, subprocess.SubprocessError):
        return {}


def earlier_pass(root, area, inputs):
    """The pass of `area` on exactly these inputs, or None."""
    return next((e for e in load(root).get(area, []) if inputs and e["inputs"] == inputs), None)


def update(root, inputs, passed, failed, artifacts):
    """Remembers the areas that passed on `inputs` and drops earlier passes of those that did not.
    Losing the record only costs a rerun, so a failed write is reported, not raised."""
    if not inputs:
        return
    saved = load(root)
    for area in [*passed, *failed]:
        others = [e for e in saved.get(area, []) if e["inputs"] != inputs]
        entry = {"inputs": inputs, "at": time.strftime("%Y-%m-%d %H:%M"), "artifacts": str(artifacts)}
        saved[area] = ([entry] if area not in failed else []) + others[:KEEP - 1]
    try:
        path = common_dir(root) / "swingcoach-verify-passes.json"
        half = path.with_suffix(f".{os.getpid()}.tmp")
        half.write_text(json.dumps(saved, indent=1))
        half.replace(path)
    except (OSError, subprocess.SubprocessError) as error:
        print(f"could not save which areas passed: {error}", flush=True)
