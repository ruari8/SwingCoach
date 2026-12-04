#!/usr/bin/env python3
"""Package one task's runs for the judge, blinded.

judge/<task>/R01..R09/{diff.patch, results.json}, judge/<task>/base (condition C tree: code only),
judge/<task>/task.md and RUBRIC.md. The label -> run mapping goes to mapping-<task>.json beside
judge/, never inside it. Removed from diffs: Markdown file hunks, `index` lines, and any hunk
touching skills or agent instructions. Results carry build, lint and test outcomes, not hidden probes.
"""
import json
import random
import re
import shutil
import sys
from pathlib import Path

E = Path(__file__).resolve().parents[1]


def scrub(diff):
    kept = []
    for chunk in re.split(r"(?=^diff --git )", diff, flags=re.M):
        header = chunk.splitlines()[0] if chunk else ""
        if re.search(r"\.md\b|\.agents/|\.claude/|AGENTS|CLAUDE", header):
            continue
        kept.append("\n".join(l for l in chunk.splitlines() if not l.startswith("index ")))
    return "\n".join(kept)


def main(task):
    runs = sorted(p.name for p in (E / "runs").iterdir() if p.name.startswith(task + "-"))
    labels = [f"R{i:02d}" for i in range(1, len(runs) + 1)]
    random.Random(f"blind-{task}-20261204").shuffle(runs)
    out = E / "judge" / task
    shutil.rmtree(out, ignore_errors=True)
    out.mkdir(parents=True)
    mapping = {}
    for label, run in zip(labels, runs):
        mapping[label] = run
        (out / label).mkdir()
        (out / label / "diff.patch").write_text(scrub((E / "runs" / run / "diff.patch").read_text()))
        grade = json.loads((E / "grades" / run / "result.json").read_text())
        (out / label / "results.json").write_text(json.dumps({
            "app_builds": grade["built"], "lint_passes": grade["lint_pass"],
            "existing_and_own_tests": grade["regression"],
        }, indent=2))
    shutil.copytree(E / "conditions" / "C", out / "base", ignore=shutil.ignore_patterns(".git", "*.md"))
    shutil.copy(E / "tasks" / f"{task}.md", out / "task.md")
    shutil.copy(E / "judge" / "RUBRIC.md", out / "RUBRIC.md")
    (E / f"mapping-{task}.json").write_text(json.dumps(mapping, indent=2))
    leaks = [l for l in labels if re.search(r"condition|AGENTS|skill|verify-swingcoach|T[12]-[ABC]-\d",
                                            (out / l / "diff.patch").read_text())]
    print(f"{task}: {len(labels)} runs packaged; possible label leaks in {leaks or 'none'}")


if __name__ == "__main__":
    main(sys.argv[1])
