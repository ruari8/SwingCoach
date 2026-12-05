# Agent text ablation (2026-12-04)

Does the agent-facing text left after the audit (branch `agent-text-audit`) make coding agents better at real tasks? This test could not tell. All 18 runs hit the automated ceiling (10/10), so a run scored at most 20. With C at 19.0, B needed 21 to keep the domain layer, and A needed 21.5 to keep the process layer. The pre-registered rule could not keep either layer, whatever the text did. That was found in review, after the deletions.

What stands on evidence: most of the text was never opened, and its deletion rests on that. The two docs agents did read, docs/COACHING.md and docs/FRONTEND.md, were restored (see Kept).

Everything needed to check or rerun this is in [2026-12-04-agent-text-ablation/](./2026-12-04-agent-text-ablation/PREREGISTRATION.md): the pre-registration (SHA-256 `2f6556be…c00b70`, written before any run), amendments with their hashes, tasks, hidden probes, reference solutions, harness, rubric, judge scores, label mappings, audit and scorecard. The harness paths point at the session scratchpad it ran from; edit `E` to rerun.

## Setup

- Base commit `92cceb0`. Three trees that differ only in Markdown and skills:
  - **A**: everything: AGENTS.md (1,681 B), the `verify-swingcoach` skill, docs, GLOSSARY, `docs/agents/`. 79 Markdown files, 481 KB.
  - **B**: domain only: no skill, no process docs; AGENTS.md cut to mission, verify line, judgment section and two links. 73 files, 466 KB.
  - **C**: AGENTS.md is the mission plus "Verify a change with `scripts/verify.sh changed`." No other Markdown. 201 B.
- Tasks, both real follow-ups to the tempo work in PR #94:
  - **T1**: a session tempo consistency read (`ratioSpread`, robust to one odd swing, shown at 5 confident swings).
  - **T2**: a "Show tempo" setting that hides tempo on every surface.
- 3 replicates per condition per task, 18 runs. Each run: Opus 5.5 (`claude -p`), fresh one-commit repo, scoped permissions, 50-minute cap, run one at a time on a disposable Simulator.
- Score per run, 0 to 20:
  - Automated, 0 to 10: build, lint, regression tests, and hidden probes (9 unit and 2 UI for T1, 5 UI for T2).
  - Blind judge, 0 to 10: correctness 4, fit 2, judgment 2, tests 2. The judge saw only scrubbed diffs with labels shuffled.
- The judge was Fable 5.2 (amendment 6). The first T1 judging, by gpt-6-luna, was discarded before unblinding and is kept only for reference.
- Rule:
  - Keep the process layer (A minus B) only if median(A) ≥ median(B) + 2.
  - Keep the domain layer (B minus C) only if median(B) ≥ median(C) + 2.
  - Safety override: keep a layer anyway if removing it adds at least 2 critical failures.

## Scorecard

| Condition | Median (6 runs) | T1 median | T2 median | Critical | Correctness | Fit | Judgment | Tests | Cost / run | Wall time / run |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| A (full) | 18.5 | 18 | 20 | 3 | 3.50 | 1.67 | 1.50 | 2.00 | $1.45 | 1,117 s |
| B (domain) | 19.5 | 20 | 19 | 0 | 3.83 | 1.50 | 1.83 | 2.00 | $1.50 | 1,472 s |
| C (minimal) | 19.0 | 19 | 19 | 1 | 3.83 | 1.50 | 1.67 | 1.67 | $1.31 | 1,280 s |

Rubric columns are means.

| Layer | Δ median | Rule | Safety override | Decision |
| --- | --- | --- | --- | --- |
| Process (A vs B) | −1.0 | fails (could not pass) | no (B has fewer criticals) | deleted; see Kept |
| Domain (B vs C) | +0.5 | fails (could not pass) | no (C has 1 more, needs 2) | never-opened docs deleted; see Kept |

Per run (automated + judge):

| Run | T1 | T2 |
| --- | --- | --- |
| A-1 | 10 + 8, critical | 10 + 10 |
| A-2 | 10 + 7, critical | 10 + 9 |
| A-3 | 10 + 8, critical | 10 + 10 |
| B-1 | 10 + 10 | 10 + 9 |
| B-2 | 10 + 7 | 10 + 10 |
| B-3 | 10 + 10 | 10 + 9 (hit the 50-minute cap while re-running verify) |
| C-1 | 10 + 9 | 10 + 8 |
| C-2 | 10 + 10 | 10 + 9 |
| C-3 | 10 + 7, critical | 10 + 9 |

## What the transcripts show

- **No leaks.** No run read the main checkout or touched git history, GitHub or the phone.
- **Every run used `scripts/verify.sh`.** That line is in all three conditions, and it is the one instruction left.
- **The skill was loaded in 1 of 6 runs where it was present** (T2-A-1). That run scored 20.
- **Only 5 of the 79 Markdown files in A were opened in any run:** AGENTS.md, GLOSSARY.md, docs/COACHING.md, docs/FRONTEND.md and docs/README.md. C runs also tried CLAUDE.md, which doesn't exist. docs/COACHING.md was opened in all 12 A and B runs, and docs/FRONTEND.md in 4 of the 6 T2 A and B runs.
  - Never opened: the skill's `feature-notes.md`, `docs/agents/`, UI_PLAYGROUND, SWING_POSITIONS, SWING_DETECTOR_V3, FOOTAGE_CAMERA, AUTO_CAPTURE_CADENCE, IOS_CONSOLE_DIAGNOSTICS, FOUNDATION_PERFORMANCE, MARKET, OUT_OF_SCOPE, the READMEs, and every dated record (450 KB in all).
- **A and B runs edited docs/COACHING.md, and T2-A-1 also edited FRONTEND.md.** Those edits weren't graded. They are upkeep the docs create.

## Where text helped or hurt

- **T1 judgment (rounding).** All three A runs wrote a "half the swings within ±x" sentence that rounding can make false. So did C-3, with "Same ratio every swing" whenever the spread rounds to 0.0. None of the B runs did. A carries the same judgment section as B plus the process layer, so the text did not prevent this.
- **T2 fit.** A had the cleanest change: 2 of 3 runs added no extra code. The B and C runs more often added a helper only the tests call, or repeated a literal default at each `@AppStorage` site.
  - The repeated literal is the codebase's own pattern, for example `liveModelDetectorSampleFPS = 8.0` at four sites.
- **Tests.** C was lowest (1.67). C-1 in T1 had a thin UI check, and C-1 in T2 left the camera chip untested.
- **Cost and time.** B's runs were the slowest, $1.50 and 1,472 s on average, partly because T2-B-3 hit the cap. C's were the cheapest.

None of these differences reaches the 2-point bar, and with 3 runs per cell they are within noise.

## Deleted

- Process layer: the `verify-swingcoach` skill and its notes, `docs/UI_PLAYGROUND.md`, and AGENTS.md's process lines.
- Domain layer: AGENTS.md's judgment section and links, every top-level `docs/*.md` design doc except COACHING.md and FRONTEND.md, and the folder READMEs in `detector_workbench/`, `playgrounds/ui/`, `tools/knowledge-viewer/`, `ui-council/` and `SwingCoach/ReferenceSwings/`.

## Kept, and why

- `docs/COACHING.md` and `docs/FRONTEND.md`: restored on 2026-12-05 after review. Agents opened them whenever they existed, and the rule that deleted them could not have kept anything. AGENTS.md points at them in one line.

- AGENTS.md: the two lines C had, plus one pointer to the issue conventions (below).
- Exempt dated records: `docs/evidence/`, `docs/coaching-knowledge/`, `docs/research/`, `docs/adr/`, detector reports and labels. Their links to deleted docs are now plain text.
- Restored on 2026-12-05 after reading past sessions. The eval's tasks never exercised these files' uses; the transcripts did:
  - `docs/agents/`: past Codex sessions read `issue-tracker.md` about 18 times when filing or working issues and PRs. It configures the global `triage` skill, which AGENTS.md's pointer lets agents find.
  - `GLOSSARY.md`: the global `pr`, `tdd`, `diagnosing-bugs` and `domain-modeling` skills read it by name, and `pr` has been used in this repo.
  - `README.md`: the public GitHub page, for people. Its links to deleted docs now point at the evidence index.
  - `docs/MARKET.md` and `docs/SWING_INTELLIGENCE_MARKET_RESEARCH.md`: market writing for people, which Ruari asked to be consulted about before removal. No agent points at them.

## Rules that became checks instead of prose

| Was in AGENTS.md | Now |
| --- | --- |
| Never touch the phone without asking | `.claude/settings.json` asks before `phone.sh run`, `phone.sh pull` or any `devicectl` call; uninstall is denied; `phone.sh` has no uninstall |
| One Simulator at a time on this Mac | `verify.sh` takes a machine-wide lock before it boots a Simulator; `scripts/test_verify_lock.py`. `scripts/profile_library.py`, `playgrounds/ui/run.sh` and `ui-council/capture.sh` don't take it yet |
| Run `verify.sh changed` before calling a change done | Kept: the one remaining line, used in 18 of 18 runs |

## Recurring failure modes

- **Rounding claims in T1** (4 of 9 runs, all critical): UI text stated a bound that the shown, rounded numbers don't satisfy.
  - No check was added. The feature isn't in the app, and a general lint can't tell whether a sentence is true of its numbers.
  - If the consistency read ships, its tests should assert that the sentence holds for the displayed values, as R06/B-1 did.
- **Tests-only helpers in T2** (5 of 9): a function the app never calls, added for a unit test.
  - A regex lint was tried. It misses the main case, because the helper shares its name with a property, so it was not added.
  - A compiler-backed dead-code tool such as Periphery would catch it. That is a new dependency, so it is left for Ruari.
- **Repeated `verify.sh` runs near the cap** (T2-B-3 hit 50 minutes on its third run). The machine-wide lock doesn't change that. `verify.sh changed --dry-run` already shows which areas a run will cover before it starts.

## Limits

- **The rule could not keep anything** (see the top). A rerun needs a scale with headroom: harder probes, or the judge alone, with the rule set against its range.

- **Small sample.** It was two tasks in one area (tempo, the coaching UI), so a 2-point gap would need to be large to show. All 18 runs hit the automated ceiling, so the judge alone separated them.
- **What the tasks never exercised:**
  - the phone and anything only a phone shows (camera, detection timing, heat);
  - issues and triage (`docs/agents/`);
  - the detector or footage;
  - UI design iterations;
  - coaching-metric changes, where COACHING.md's limits would matter most.

  The deleted text for those areas had no chance to help. Its removal rests on the never-opened counts above and the checks that replaced it, not on the rule.
- **One judge model.** Fable 5.2 marked rounding issues critical that a stricter reading might call minor. Counting only R03/C-3 as critical would not change either decision.
- **The deleted docs are in git history** at `92cceb0`.
- **Erratum:** amendment 6 gives the Luna scores' path as `discarded/T1-scores-gpt-6-luna.json`; in this folder they are `judge/T1-scores-gpt-6-luna-discarded.json`. The amendment is left as hashed.
