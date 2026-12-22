# Evidence index

Dated investigations, newest first. Read this table before reconstructing status from git history, worktrees, or issues. `scripts/lint_repo.py` fails unless each dated file has exactly one row.

Auto-capture cadence work was tracked in [issue #28](https://github.com/ruari8/SwingCoach/issues/28) (closed). How to collect and analyze the diagnostics was in AUTO_CAPTURE_CADENCE.md, removed 2026-12-04 (git history at `92cceb0`). Raw logs and clips live under the ignored `.verification-artifacts/issue-28/`.

| Date | Investigation | Status | Next step |
| --- | --- | --- | --- |
| 2026-12-22 | [Measuring swings while Auto records](./2026-12-22-measuring-during-auto.md) | 22 min on the phone with measuring on: 27 of 27 swings read in 0.9 s, heat never past fair. Four range sessions with the camera on: always nominal | On by default; a hot phone skips it. Check the thermal state in the next session's diagnostics |
| 2026-12-04 | [Agent text ablation: does the agent-facing text help?](./2026-12-04-agent-text-ablation.md) | Inconclusive: every run hit the automated ceiling, so the +2 rule could not keep either layer (A 18.5, B 19.5, C 19.0 of 20). Never-opened text deleted; docs agents read, or that issues, PRs and skills use, kept | Rerun with a scale that has headroom and with phone, detector or coaching-metric tasks |
| 2026-11-27 | [Auto clip file size](./2026-11-27-clip-size.md) | 240 fps clips average 23.6 MB; 25% is hidden frames before the clip because the writer puts a keyframe only every 2 s | Ruari to sign off a shorter keyframe interval, then a phone cadence run |
| 2026-11-06 | [Range session: missed swings under floodlights](./2026-11-06-range-session-missed-swings.md) | Cause found: real shots rejected only by a zero club sequence (clubhead blurs under floodlights). Pose rescue recovers 12/12 on the Nov 6 video; fixtures 54/54 at 16 and 12 fps, unseen 19/19 | Confirm at the range with the fix installed |
| 2026-10-23 | [Range session: quiet rollover on the phone](./2026-10-23-range-session-quiet-rollover.md) | Quiet rollover works: 3 of 48 clips have gaps, longest 107 ms, none in the downswing. One forced 60 s rollover hit a swing; 120 fps had zero handoff drops | Jitter treated as resolved. `quiet-rollover-v2` raises the forced limit to 120 s; removing encoder handoffs is optional future work |
| 2026-10-12 | [Range session: standby writer on the phone](./2026-10-12-range-session-standby-writer.md) | Standby writer works and cut drops per file switch by about two thirds; 8 of 44 clips still have gaps (rollover drops plus unexplained bursts) | Superseded by Oct 23 |
| 2026-10-04 | [Auto writer handoff stall](./2026-10-04-handoff-stall.md) | Fix in `836039d` device-tested on Oct 12: queue stall gone, smaller rollover drops remain | Superseded by Oct 12 |
| 2026-09-14 | [Range session: remaining gaps and practice-swing false positive](./2026-09-14-range-session-investigation.md) | Gaps led to the Oct 4 investigation; the false positive is reproduced but unfixed | Fix the gate that falsely passes (see doc) |
| 2026-09-11 | [Consecutive-recording candidate](./2026-09-11-auto-cadence-fix.md) | Committed in `4465823` on Oct 4; not accepted as a complete jitter fix | Superseded by Oct 4 |
| 2026-09-10 | [Auto jitter: overlapping chunks](./2026-09-10-auto-cadence-investigation.md) | Diagnosis implemented by the Sep 11 candidate | None |
| 2026-09-06 | [Cadence measurements (JSON)](./2026-09-06-auto-cadence.json) | Raw September cadence measurements (tables since cut from AUTO_CAPTURE_CADENCE.md; see git history) | None |
