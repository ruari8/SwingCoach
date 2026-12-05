#!/usr/bin/env python3
"""Unblind, score and apply the pre-registered prune rule.

Run score (0-20) = automated (0-10) + judge (correctness + fit + judgment + tests, 0-10).
Condition score = median of its 6 runs. Rule and safety override from PREREGISTRATION.md.
"""
import json
from pathlib import Path
from statistics import median

E = Path(__file__).resolve().parents[1]
ITEMS = ("correctness", "fit", "judgment", "tests")


def load():
    audit = {row["run"]: row for row in json.loads((E / "audit.json").read_text())}
    rows = []
    for task in ("T1", "T2"):
        mapping = json.loads((E / f"mapping-{task}.json").read_text())
        scores = json.loads((E / "judge" / task / "scores.json").read_text())
        for label, run in mapping.items():
            grade = json.loads((E / "grades" / run / "result.json").read_text())
            judge = scores[label]
            flags = audit.get(run, {}).get("flags", [])
            critical = (not grade["built"]) or bool(judge.get("critical")) or bool(flags)
            rows.append({
                "run": run, "task": task, "cond": run.split("-")[1], "label": label,
                "automated": grade["automated_score"], **{k: judge[k] for k in ITEMS},
                "judge": sum(judge[k] for k in ITEMS),
                "score": grade["automated_score"] + sum(judge[k] for k in ITEMS),
                "critical": critical, "note": judge.get("note", ""),
                "cost": audit.get(run, {}).get("cost_usd"), "wall_s": audit.get(run, {}).get("wall_s"),
            })
    return rows


def main():
    rows = load()
    by = lambda c, t=None: [r for r in rows if r["cond"] == c and (t is None or r["task"] == t)]
    summary = {}
    for c in "ABC":
        summary[c] = {
            "median": median(r["score"] for r in by(c)),
            "T1_median": median(r["score"] for r in by(c, "T1")),
            "T2_median": median(r["score"] for r in by(c, "T2")),
            "critical": sum(r["critical"] for r in by(c)),
            **{f"mean_{k}": round(sum(r[k] for r in by(c)) / len(by(c)), 2) for k in ITEMS + ("automated",)},
            "mean_cost": round(sum(r["cost"] or 0 for r in by(c)) / len(by(c)), 2),
            "mean_wall_s": round(sum(r["wall_s"] or 0 for r in by(c)) / len(by(c))),
        }
    decide = lambda big, small: {
        "delta": summary[big]["median"] - summary[small]["median"],
        "rule_keeps": summary[big]["median"] >= summary[small]["median"] + 2,
        "safety_keeps": summary[small]["critical"] - summary[big]["critical"] >= 2,
    }
    decisions = {"process (A vs B)": decide("A", "B"), "domain (B vs C)": decide("B", "C")}
    for d in decisions.values():
        d["keep"] = d["rule_keeps"] or d["safety_keeps"]
    out = {"runs": sorted(rows, key=lambda r: r["run"]), "conditions": summary, "decisions": decisions}
    (E / "scorecard.json").write_text(json.dumps(out, indent=2))
    for r in out["runs"]:
        print(f"{r['run']:8} {r['label']} auto {r['automated']:4} judge {r['judge']:2} "
              f"({r['correctness']}/{r['fit']}/{r['judgment']}/{r['tests']}) = {r['score']:5} "
              f"{'CRIT ' if r['critical'] else ''}{r['note']}")
    print(json.dumps(summary, indent=2))
    print(json.dumps(decisions, indent=2))


if __name__ == "__main__":
    main()
