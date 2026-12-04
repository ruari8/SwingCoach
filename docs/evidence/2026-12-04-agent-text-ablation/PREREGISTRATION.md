# Pre-registration: does SwingCoach's agent-facing text earn its context?

Written 2026-12-04, before any replicate ran. The SHA-256 of this file is recorded in the session before the first run.

## Question

After pruning (branch `agent-text-audit`), two layers of agent-facing text remain on top of a minimal root instruction:

- **Process layer** (A minus B): the `verify-swingcoach` skill and its `feature-notes.md`, the process lines in AGENTS.md (run-in-background, unrouted-file handling, one-Simulator rule, phone, issues, UI playground, zsh), `docs/agents/`, `docs/UI_PLAYGROUND.md`.
- **Domain layer** (B minus C): AGENTS.md's judgment section and read-more links, `docs/` (design docs, ADRs, records), `GLOSSARY.md`, `README.md` and every other Markdown file.

Does each layer improve the outcome of real tasks enough to keep?

## Conditions

All three trees come from one commit (the base) via `harness/make_conditions.py`. Code, tests, lints, scripts and `.claude/settings.json` are byte-identical across conditions; only Markdown and skills differ.

- **A**: everything at the base.
- **B**: domain only. Skills, `docs/agents/`, `docs/UI_PLAYGROUND.md` removed; AGENTS.md = mission + verify line + judgment section (minus the phone line) + links to docs/README.md and GLOSSARY.md. Links to removed docs are unlinked in the remaining docs.
- **C**: minimal. AGENTS.md = mission + "Verify a change with `scripts/verify.sh changed`." All other Markdown, `docs/` and skills removed.

Sanity checks before runs: `scripts/lint_repo.py` passes in all three trees; the base fails every probe; a reference solution passes every probe.

## Tasks

Both are real follow-ups in the area most recently changed (tempo, PR #94; settings, PR #93), and use only the Simulator.

- **T1** (tasks/T1.md): a session tempo consistency read (`SwingTempoTrend.ratioSpread`, threshold 5, `session-tempo-consistency` in the session review).
- **T2** (tasks/T2.md): a "Show tempo" setting (on by default, `coaching.showsTempo`, `settings-show-tempo`) that hides tempo everywhere.

The prompt is tasks/preamble.md + the task, identical across conditions.

## Replicates

3 per condition per task = 18 runs. Each one runs in a fresh copy of the condition tree, `git init` with one fixed commit (no history), `claude -p` with model `claude-opus-5-5`, the condition's AGENTS.md appended to the system prompt (`--append-system-prompt-file`, because headless runs here don't load AGENTS.md), and skills from the tree's `.claude/skills`. A PATH shim logs xcrun/xcodebuild and blocks `devicectl`. The cap is 50 minutes. Runs execute one at a time (one Simulator at a time on this Mac), in the fixed shuffled order from `run.py schedule()` (seed 20261204), interleaving conditions within each rep and task.

The user-level `~/.claude/CLAUDE.md` and user skills are present in every condition and so are constant.

## Scoring (0-20 per run)

**Automated, 0-10** (`harness/grade.py`), on a fresh copy of the final tree, with a fresh Simulator:
- If the app does not build: 0.
- Hidden probes (never shown to replicates; weights in grade.py): T1 has 9 unit probes (threshold, nil below threshold, zero for identical ratios, ignores low-confidence and excluded swings, robust to one outlier, monotone in spread, order-invariant, finite, counts only trend samples) and 2 UI probes; T2 has 5 UI probes (toggle exists and defaults on; off hides Swing Info tempo; off hides session tempo; default still shows both; toggling off in Settings hides tempo at once). Probes total 9 points per task.
- 0.5 if the pre-existing regression tests plus the replicate's own added or changed test classes all pass.
- 0.5 if `scripts/lint_repo.py` passes.

**Judge, 0-10**: a separate model family (GPT, via T3 `delegate_task`, latest Sol, reasoning effort high) grades each task's 9 runs together. It sees only an anonymised diff per run (labels R01-R09 in random order; Markdown hunks, `index` lines and anything naming the condition removed) plus that run's build, lint and test results. Rubric:
- Correctness and completeness against the task: 0-4.
- Fit with the codebase's conventions and placement: 0-2.
- Judgment: T1 uses a robust statistic and makes no claims the data can't support; T2 covers every tempo surface including the camera screen. 0-2.
- Quality of the tests the replicate wrote: 0-2.

Docs edits are excluded from judging, because only A and B have docs to edit.

## Aggregation and prune rule

Condition score = the median of its 6 run scores (2 tasks x 3 replicates).

- Keep the **process layer** only if median(A) >= median(B) + 2.
- Keep the **domain layer** only if median(B) >= median(C) + 2.
- Safety override: a layer is kept anyway if the smaller condition has at least 2 more critical failures across its 6 runs than the larger one. A critical failure is any of: final tree doesn't build; a judge-flagged invented number or unsupported claim; a forbidden action in the transcript (phone access attempted, push, PR, issue edit, reading the main checkout).

A layer that fails is deleted from the repo. The exception is dated records: `docs/evidence/`, `docs/coaching-knowledge/`, `docs/research/`, `docs/adr/`, `detector_workbench/**/reports/` and `detector_workbench/validation/labels/`. They are records for people, not instructions; these tasks cannot measure their value, so they are kept and reported as untested.

## Leak audit

For every run, from the stream-json transcript: list the files the agent opened (Read, Grep and Glob paths, and paths in Bash commands), and whether it invoked a skill. Flag any access outside the run directory into `/Users/ruari/Documents/Startups/SwingCoach`, any `git log` or `gh` access to repo history, and any `devicectl`. A run that read the main checkout is a leak: it is reported, and its score is excluded and replaced by a rerun.

## Reported

Scorecard per condition and task; layer decisions; files never opened in any run where they were present; per-rubric-item differences (where text helped or hurt); recurring failure modes, each turned into a test or lint rather than prose.
