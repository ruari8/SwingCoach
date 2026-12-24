"""Remembers which working tree each area last passed on, so `changed` can skip an
area nothing has touched since.

The question is the one `changed` already asks about main ("which areas can observe
these files?"), asked about the last tree the area passed on instead. A pass is only
reused when the same rules that would route a file to the area say no file changed
since then can reach it. Shared by every worktree of the clone.
"""
import json
import os
import subprocess
import tempfile
import time
from pathlib import Path

import routing

KEEP = 20  # passes remembered per area
# A change here can alter what an area runs or which files reach it: nothing earlier counts.
RUNNER = "scripts/verification/"
# Code that no rule places could be observed anywhere, so it also voids every earlier pass.
CODE = (".swift", ".mlmodel", ".mlpackage", ".xcconfig", ".plist", ".pbxproj", ".xctestplan")


def git(root, *args, env=None):
    result = subprocess.run(["git", "-C", str(root), *args], capture_output=True, text=True, env=env)
    return result.stdout.strip() if result.returncode == 0 else None


def store(root):
    return Path(git(root, "rev-parse", "--path-format=absolute", "--git-common-dir")) / "swingcoach-verify-passes.json"


def snapshot(root):
    """The working tree as a git tree: committed, uncommitted and untracked files.
    Built in a scratch index, so the caller's staged files are left alone."""
    with tempfile.TemporaryDirectory() as scratch:
        env = {**os.environ, "GIT_INDEX_FILE": str(Path(scratch) / "index")}
        if git(root, "read-tree", "HEAD", env=env) is None or git(root, "add", "-A", env=env) is None:
            return None
        return git(root, "write-tree", env=env)


def load(root):
    try:
        saved = json.loads(store(root).read_text())
        return saved if isinstance(saved, dict) else {}
    except (OSError, ValueError):
        return {}


def record(root, area, tree, toolchain, artifacts, areas_by_test):
    """Remembers that `area` passed on `tree`, unless a file it observes was edited during the run."""
    now = snapshot(root)
    if not tree or not now:
        return
    edited = git(root, "diff", "--name-only", "--no-renames", tree, now)
    if edited is None or reaches(area, edited.splitlines(), areas_by_test):
        return
    saved = load(root)
    entry = {"tree": tree, "toolchain": toolchain, "at": time.strftime("%Y-%m-%d %H:%M"), "artifacts": str(artifacts)}
    older = [e for e in saved.get(area, []) if (e["tree"], e["toolchain"]) != (tree, toolchain)]
    saved[area] = [entry, *older][:KEEP]
    path = store(root)
    half = path.with_suffix(f".{os.getpid()}.tmp")
    half.write_text(json.dumps(saved, indent=1))
    half.replace(path)


def reaches(area, paths, areas_by_test):
    """Whether a change to `paths` could alter what `area` finds."""
    if any(p.startswith(RUNNER) for p in paths):
        return True
    routed, _, unrouted = routing.route(paths, areas_by_test)
    return area in routed or any(p.endswith(CODE) or ".mlpackage/" in p for p in unrouted)


def earlier_pass(root, area, tree, toolchain, areas_by_test):
    """The newest pass of `area` that still stands for `tree`, or None."""
    if not tree:
        return None
    for entry in load(root).get(area, []):
        if entry["toolchain"] != toolchain:
            continue
        changed = git(root, "diff", "--name-only", "--no-renames", entry["tree"], tree)
        # None: git has since dropped that tree, so what changed is unknown.
        if changed is not None and not reaches(area, changed.splitlines(), areas_by_test):
            return entry
    return None
