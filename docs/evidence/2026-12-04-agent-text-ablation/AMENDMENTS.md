# Amendments before the first replicate

Recorded 2026-12-04T14:56Z. No replicate has run.

1. Judge model: no "Sol" model is offered by T3 here (`orchestrator_capabilities` lists Codex gpt-6-luna and gpt-5.6-luna). The judge is **gpt-6-luna, reasoningEffort high**, the latest GPT listed.
2. Condition C keeps non-Markdown data under docs/ (coaching-knowledge JSON, evidence JSON) because scripts and tests read it; only Markdown and skills are removed. (The first draft removed docs/ entirely, which would have made C differ in data, not only text.)
3. Base commit is 92cceb00c7bd1aba97256df4c50bc6af83a7e64e (adds a lint fix for folder-only ignore patterns, found by the pre-run sanity check: A's lint failed in a clean export).
4. Sanity check results (lint + script tests pass in A, B and C clean trees) recorded before runs; probe validation results appended below when done.

## Permissions (before runs)

5. Replicates do not run with `--dangerously-skip-permissions` (auto-mode refused a detached bypass launch). Each runs in `--permission-mode default` with an allowlist in `run.py` (`ALLOWED`: file tools, Skill, verify.sh, lint, unittest, xcodebuild, simctl, xcresulttool, local git, read-only shell) and `DISALLOWED` (gh, git push, devicectl, phone.sh, web). Refused tools are identical across conditions. Runs execute as tracked background jobs, two replicates per job.

## Probe validation (before runs)

| Tree | Builds | Probe points | Automated score |
| --- | --- | --- | --- |
| base, T1 | yes | 0 (probes don't compile: no `ratioSpread`) | 1.0 |
| reference, T1 (median absolute deviation, read beside the combined card) | yes | 9 | 10.0 |
| base, T2 | yes | 1 (only "default still shows tempo" passes) | 2.0 |
| reference, T2 | yes | 9 | 10.0 |

The do-nothing floor is 1.0 (T1) and 2.0 (T2).

## Amendment 6 (2026-12-04, before any unblinding)

The judge is now Fable 5.2 (claude-fable-5-2) for both tasks, replacing gpt-6-luna (amendment 1). Ruari stopped using OpenAI models and does not trust Luna's grading. Luna's T1 scores were set aside unread-by-score-script in `discarded/T1-scores-gpt-6-luna.json` and are not used. Fable is a different model from the replicates' Opus 5.5. Rubric, blinding and packaging are unchanged; the judge sees only `judge/<task>/`.
