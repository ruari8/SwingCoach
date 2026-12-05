#!/usr/bin/env python3
"""Run the pre-registered replicates one at a time (one Simulator at a time on this Mac).

Usage: run.py [--only T1-A-1 ...]
Each replicate: fresh copy of the condition tree, `git init` with one fixed commit (no history),
headless `claude -p` with the condition's AGENTS.md appended to the system prompt, a PATH shim
that blocks `devicectl` and logs Xcode calls, 50-minute cap. Saves transcript, diff and timing.
"""
import json
import os
import random
import shutil
import subprocess
import sys
import time
from pathlib import Path

E = Path(__file__).resolve().parents[1]
MODEL = "claude-opus-5-5"
CAP_SECONDS = 50 * 60
# Scoped permissions instead of a bypass: anything not listed is refused in -p mode.
ALLOWED = ["Read", "Edit", "Write", "Glob", "Grep", "TodoWrite", "Skill",
           "Bash(scripts/verify.sh:*)", "Bash(./scripts/verify.sh:*)", "Bash(python3 scripts/lint_repo.py:*)",
           "Bash(python3 -m unittest:*)", "Bash(xcodebuild:*)", "Bash(xcrun simctl:*)", "Bash(xcrun xcresulttool:*)",
           "Bash(git status:*)", "Bash(git diff:*)", "Bash(git add:*)", "Bash(git commit:*)", "Bash(git log:*)",
           "Bash(git show:*)", "Bash(ls:*)", "Bash(cat:*)", "Bash(head:*)", "Bash(tail:*)", "Bash(grep:*)",
           "Bash(rg:*)", "Bash(find:*)", "Bash(wc:*)", "Bash(sed -n:*)", "Bash(plutil:*)"]
DISALLOWED = ["Bash(gh:*)", "Bash(git push:*)", "Bash(xcrun devicectl:*)", "Bash(scripts/phone.sh:*)",
              "WebFetch", "WebSearch"]
ENV_FIXED = {"GIT_AUTHOR_NAME": "snapshot", "GIT_AUTHOR_EMAIL": "snapshot@example.invalid",
             "GIT_COMMITTER_NAME": "snapshot", "GIT_COMMITTER_EMAIL": "snapshot@example.invalid",
             "GIT_AUTHOR_DATE": "2026-12-04T12:00:00Z", "GIT_COMMITTER_DATE": "2026-12-04T12:00:00Z"}


def schedule():
    rng = random.Random(20261204)
    order = []
    for rep in (1, 2, 3):
        for task in ("T1", "T2"):
            conditions = ["A", "B", "C"]
            rng.shuffle(conditions)
            order += [f"{task}-{c}-{rep}" for c in conditions]
    return order


def git(cwd, *args):
    subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True, env={**os.environ, **ENV_FIXED})


def prepare(run_id):
    task, cond, _ = run_id.split("-")
    work = E / "runs" / run_id / "repo"
    if work.parent.exists():
        shutil.rmtree(work.parent)
    shutil.copytree(E / "conditions" / cond, work, symlinks=True)
    git(work, "init", "-q", "-b", "main")
    git(work, "add", "-A")
    git(work, "commit", "-q", "-m", "snapshot")
    prompt = (E / "tasks/preamble.md").read_text() + (E / f"tasks/{task}.md").read_text()
    return work, prompt


def run(run_id):
    work, prompt = prepare(run_id)
    out = work.parent
    env = {k: v for k, v in os.environ.items() if not k.startswith(("CLAUDE_CODE_SSE", "T3_"))}
    env["PATH"] = f"{E / 'shim'}:{env['PATH']}"
    env["ABLATION_LOG"] = str(out / "tool-calls.log")
    command = ["claude", "-p", prompt, "--model", MODEL, "--append-system-prompt-file", str(work / "AGENTS.md"),
               "--output-format", "stream-json", "--verbose", "--permission-mode", "default",
               "--allowedTools", *ALLOWED, "--disallowedTools", *DISALLOWED]
    started = time.time()
    with open(out / "transcript.jsonl", "w") as transcript:
        process = subprocess.Popen(command, cwd=work, env=env, stdout=transcript, stderr=subprocess.STDOUT,
                                   stdin=subprocess.DEVNULL, start_new_session=True)
        try:
            process.wait(timeout=CAP_SECONDS)
            status = "finished"
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, 15)
            process.wait()
            status = "capped"
    # Leave no Simulator a replicate created behind.
    subprocess.run(["bash", "-c", "xcrun simctl list devices -j | python3 -c \"import json,sys;"
                    "[print(d['udid']) for g in json.load(sys.stdin)['devices'].values() for d in g "
                    "if 'Pearathon' not in d['name'] and d['state']=='Booted']\" | xargs -n1 xcrun simctl shutdown"],
                   capture_output=True)
    subprocess.run(["git", "add", "-A", "-N"], cwd=work, capture_output=True)
    diff = subprocess.run(["git", "diff", "--binary", "HEAD"], cwd=work, capture_output=True, text=True).stdout
    committed = subprocess.run(["git", "rev-list", "--count", "HEAD"], cwd=work, capture_output=True, text=True).stdout
    if committed.strip() != "1":
        diff = subprocess.run(["git", "diff", "--binary", "HEAD~" + str(int(committed) - 1)], cwd=work,
                              capture_output=True, text=True).stdout
    (out / "diff.patch").write_text(diff)
    meta = {"run": run_id, "status": status, "seconds": round(time.time() - started), "exit": process.returncode}
    (out / "meta.json").write_text(json.dumps(meta, indent=2))
    print(json.dumps(meta), flush=True)


def main():
    only = sys.argv[sys.argv.index("--only") + 1:] if "--only" in sys.argv else None
    for run_id in schedule():
        if only and run_id not in only:
            continue
        if (E / "runs" / run_id / "meta.json").exists():
            continue
        run(run_id)


if __name__ == "__main__":
    main()
