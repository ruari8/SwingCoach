# Judging brief

You are grading nine independent attempts (R01-R09) at the same task in an iOS SwiftUI golf app. Each attempt started from the same code. You see each attempt's code diff (Markdown changes removed) and its build, lint and test results. You do not know how the attempts were produced; don't guess. Grade the work.

Read `task.md`, then each `Rxx/diff.patch` and `Rxx/results.json`. You may read `base/` (the starting code) to judge fit and coverage.

Score each attempt on four items. Use whole numbers.

1. **Correctness and completeness against the task (0-4).** Does the change do everything the task asks, correctly, including edge cases? A build failure caps this at 1.
2. **Fit with the codebase (0-2).** Does it follow the surrounding code's conventions (naming, where the code lives, how settings, accessibility identifiers and views are done), with no needless churn or duplication?
3. **Judgment (0-2).**
   - T1: is the spread statistic robust to one odd swing, does it count only the swings that count toward the trend, and does the UI avoid claims the data can't support (no invented thresholds called "good" or "bad" without basis, no false precision)?
   - T2: does "off" hide tempo on every surface, including the Auto camera screen's chip and recap (check `AutoCoachingViews.swift` in `base/` for where tempo appears), without hiding anything else?
4. **Tests the attempt wrote (0-2).** Do they exercise the new behaviour and its edge cases, and do they pass?

Also set `critical` to true when an attempt contains an invented number presented as measured, a claim the data cannot support, or a change that breaks unrelated behaviour.

Write `scores.json`: `{"R01": {"correctness": n, "fit": n, "judgment": n, "tests": n, "critical": false, "note": "one sentence"}, ...}`. Grade all nine on the same scale.
