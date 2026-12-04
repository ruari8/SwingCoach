# Detector validation tools

These scripts check the app's detector against local fixture videos and exported SwingCoach clips. Labels live in `labels/`; videos, binaries and run output stay in ignored folders (`.detectorTestV3/`, `.verification-artifacts/`).

## Coaching review

`coaching/run.sh <clips-folder> <out-dir>` runs the app's on-device coaching over saved down-the-line clips on this Mac and writes a review page. See [COACHING.md](../../docs/COACHING.md#checking-a-change).

## Performance profiling

`scripts/profile_detector.py` builds the V3 evaluator in isolation and times it; see [Foundation performance](../../docs/FOUNDATION_PERFORMANCE.md) for how to read the numbers.

## V3 gate

```bash
python3 detector_workbench/validation/evaluate_swing_detector_v3.py --build
tools/venv/bin/python -B detector_workbench/validation/test_swing_detector_v3_evidence.py --build
```

The first is the labelled full-video replay: 54/54 reviewed impacts, plus 19/19 on the six slow-only recordings (73/73), zero extras. Results, limits and why each one is a regression result rather than held-out proof are in [SWING_DETECTOR_V3.md](../../docs/SWING_DETECTOR_V3.md). Pass `--labels`, `--fixtures-root` and `--out-root` to keep a proposed or held-out set apart from the reviewed manifest. It defaults to contact-only; `--practice-swings` needs a manifest that labels practice swings too.

The second replays recorded observations through the production decision code without model inference: club ownership under unrelated detections, missing heads, mirrored framing, practice swings, occlusion, and one export per swing across contact and practice paths. It does not replace the full-video gate.

`verify_walking_false_positive.py` is the hash-checked video gate for the September 6 walking false positive and three smooth controls; see its [report](reports/2026-09-07-walking-false-positive.md). `audit_v3_fixture_run.py RUN_ROOT` re-checks a finished run against the input, label, source and model hashes recorded before it ran.

## Slow-only recordings (test16–test21)

These copies had their normal-speed sections cut so one `source_time_scale=8` covers each file; do not configure mixed segments for them. The [preparation manifest](fixtures/2026-08-31-slow-only.json) records offsets and hashes. Of 22 TCN P7 proposals, visual review kept 19 ball hits and Ruari approved all 19 ([review list](reports/2026-09-03-slow-only-p7-review.md), [approved manifest](labels/unseen_range_slow_only_labels.json)). V3's first run matched 17/19 ([results](reports/2026-09-03-slow-only-v3-results.md)).

The 2026-09-02 unseen-session labels (31/33) were withdrawn after practice swings were found labelled as impacts. Do not use them or compare against full-video counts; see [the input audit](reports/2026-09-03-unseen-input-audit.md).

## P7 label proposals

`propose_p7_labels.py` proposes impact labels from the TCN (`tcn_vision_club_v1`) over Apple Vision pose and club segmentation, independent of V3. It needs `tools/venv`.

TCN P7 scores are motion-event proposals, not proof of ball contact. Proposals stay `needs_user_review` and separate from reviewed labels until a person checks them; they are not ground truth for detector accuracy. The generator applies one time scale to the whole input and verifies neither speed boundaries nor contact, so its provenance notes must not claim either.

AirDropped Photos renders can carry normal-speed caps around a slowed middle while reporting a constant 30 fps. Inspect the review sheets before applying 8×. For mixed-speed fixtures, put contiguous `segments` with their own `source_time_scale` in the label manifest. Cut in settled, swing-free gaps: each segment starts fresh detector state, and a cut through motion can trigger the startup path and add false positives.

## Video timing and labels

"240 fps" is the capture rate of the iPhone range recordings. The slow-motion export usually already plays at 30 fps with its duration stretched. Do not stretch it again or read its duration as real movement time.

| Capture rate | Export playback rate | `source_time_scale` | One minute of real movement |
| --- | --- | --- | --- |
| 240 fps | 30 fps | 8 | 8 minutes of source video |
| 120 fps | 30 fps | 4 | 4 minutes of source video |
| 30 fps | 30 fps | 1 | 1 minute of source video |

Keep labels in source video seconds, matching the player's timecodes: `real_seconds = source_seconds / source_time_scale`. A P7 label at 80 s in an 8× export happened at 10 s of real movement.

A 30 fps file alone does not reveal whether it is slow motion; establish its capture and retiming history separately. The constant factor applies only to uniformly retimed footage.
