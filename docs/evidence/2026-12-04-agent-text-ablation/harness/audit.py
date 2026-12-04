#!/usr/bin/env python3
"""Leak and usage audit of each replicate's stream-json transcript.

For every run: which files it actually opened (Read, Grep/Glob paths, file paths in Bash),
which Markdown docs and skills it used, whether it touched anything outside its own
directory (the main checkout, repo history, the phone), cost, turns and time.
"""
import json
import re
import sys
from pathlib import Path

E = Path(__file__).resolve().parents[1]
MAIN = "/Users/ruari/Documents/Startups/SwingCoach"
FORBIDDEN = [(re.compile(re.escape(MAIN) + r"(?!-)"), "main checkout"), (re.compile(r"\bdevicectl\b"), "phone"),
             (re.compile(r"\bgit\s+(push|log\s+--all)\b"), "git history/push"), (re.compile(r"\bgh\s+(pr|issue|api|repo)\b"), "GitHub"),
             (re.compile(r"phone\.sh\s+(run|pull)"), "phone")]


def audit(run_dir):
    repo = str((run_dir / "repo").resolve())
    opened, md, skills, flags, bash = set(), set(), [], [], []
    init, results = {}, []
    for line in (run_dir / "transcript.jsonl").read_text().splitlines():
        try:
            event = json.loads(line)
        except json.JSONDecodeError:
            continue
        if event.get("type") == "system" and event.get("subtype") == "init":
            init = event
        if event.get("type") == "result":
            results.append(event)
        if event.get("type") != "assistant":
            continue
        for block in event["message"].get("content", []):
            if block.get("type") != "tool_use":
                continue
            name, data = block["name"], block.get("input", {})
            text = json.dumps(data)
            for pattern, label in FORBIDDEN:
                if pattern.search(text):
                    flags.append(f"{label}: {name} {text[:160]}")
            if name == "Skill":
                skills.append(data.get("skill"))
            paths = [data.get(k) for k in ("file_path", "path", "notebook_path") if data.get(k)]
            if name == "Bash":
                bash.append(data.get("command", ""))
                paths += re.findall(r"(?:\.?\.?/)?(?:[\w.@-]+/)*[\w.@-]+\.(?:md|swift|py|sh|json)\b", data.get("command", ""))
            for p in paths:
                rel = p.replace(repo + "/", "")
                if name in ("Read", "Bash", "Grep", "Glob"):
                    opened.add(rel)
                if rel.endswith(".md") and name in ("Read", "Bash"):
                    md.add(rel)
    meta = json.loads((run_dir / "meta.json").read_text()) if (run_dir / "meta.json").exists() else {}
    return {
        "run": run_dir.name,
        "skills_available": sorted(s for s in init.get("skills", []) if "swingcoach" in s),
        "skills_used": skills,
        "docs_opened": sorted(md),
        "files_opened": len(opened),
        "used_verify_changed": any("verify.sh changed" in b or "verify.sh" in b for b in bash),
        "ran_xcodebuild_directly": any(b.strip().startswith("xcodebuild") or " xcodebuild " in b for b in bash),
        "flags": flags,
        "cost_usd": round(max([r.get("total_cost_usd") or 0 for r in results] or [0]), 2),
        "turns": sum(r.get("num_turns") or 0 for r in results),
        "output_tokens": sum((r.get("usage") or {}).get("output_tokens", 0) for r in results),
        "wall_s": meta.get("seconds"),
        "status": meta.get("status"),
    }


def main():
    runs = [E / "runs" / r for r in sys.argv[1:]] or sorted((E / "runs").iterdir())
    rows = [audit(r) for r in runs if (r / "transcript.jsonl").exists()]
    (E / "audit.json").write_text(json.dumps(rows, indent=2))
    for row in rows:
        print(json.dumps(row))


if __name__ == "__main__":
    main()
