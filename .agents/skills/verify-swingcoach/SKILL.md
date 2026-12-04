---
name: verify-swingcoach
description: Prove a SwingCoach iOS change works before calling it done. Use after changing app code under SwingCoach/, when asked to test, reproduce, or show the app on Simulator or a connected iPhone, or when choosing which tests a change needs.
---

# Verify SwingCoach

1. `scripts/verify.sh changed --dry-run` shows which areas can observe your files; `scripts/verify.sh changed` runs them. Add `--only TestClass[/testMethod]` to narrow. Read the last line (`PASS`, `FAIL` or `BLOCKED <reason>`) and the exit status; evidence is in `.verification-artifacts/verify/`.
2. For every `note:` and `unrouted:` line, either drive the behaviour with a focused XCUITest in `SwingCoachUITests/` (keep it if the behaviour is worth protecting), or list the claim as unverified. To let Ruari watch, open the Simulator in T3's Device panel (`device_open`).
3. Report one verdict per check: the assertion that observed the change and the artifact path, or the failing assertion, or the missing condition.

## What the Simulator cannot prove

No camera, the Mac's microphone, no real capture frame timing, and no Vision body pose (so no swing positions or coaching measurements; UI tests use stored fixtures). Camera fps, audio, rotation, Auto detection timing, positions, heat and speed need the phone. Coaching numbers on real clips: `detector_workbench/validation/coaching/run.sh` on the Mac.

## The phone

Ask Ruari first and wait for "phone ready". A phone can show as available while it is locked or upstairs. Then `scripts/phone.sh check`, `run` or `pull <dir>`; pull diagnostics before installing, because they rotate. Record each step a person performed. Traps by area are in [references/feature-notes.md](references/feature-notes.md).
