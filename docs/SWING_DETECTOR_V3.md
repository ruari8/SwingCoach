# SwingDetectorV3

V3 is the detector used by live Capture, Replay Debug, and Trim/import detection. Code: `SwingCoach/Models/SwingDetectorV3/`. It runs the `SwingObjectsYOLO11n` object model and Apple Vision body pose on sampled frames and returns `strikeSupported`, `nonContactSupported`, or `unresolved`. Only `strikeSupported` exports a clip.

## What it must establish

A saved swing makes two claims: this golfer made a golf stroke, and a ball was struck during it. A practice swing meets the first without the second; nudging a ball into place meets contact without the stroke. No single pose or vanishing white object proves both.

The requirements do not compensate for each other. A strong swing arc cannot make up for not knowing which ball moved, and unrelated ball disappearances cannot make up for a covered target. Model confidence and evidence scores are measurements, not probabilities of a real shot.

The rules are deterministic; the observations are not. If the ball and its aftermath stay hidden, a strike and a practice swing look identical, and the answer is unresolved, not "practice swing".

Cases that set the design:
- Several balls as drill markers: only the selected target decides the shot.
- Club covers the ball at address: never switch to a spare because it is visible.
- A one-frame clubhead lookalike (jumper, logo, shoe) cannot reassign the target.
- A neighbour's swing is never contact evidence.
- A new ball at a new spot starts a fresh target history.
- Camera movement is never a swing or a departure.

## Why the relationships matter

- A single low-confidence clubhead box cannot move the target. Retargeting needs repeated evidence for the same ball ID.
- Golfer-relative target depth replaces the old 68% image line, so test15's higher framing is valid while upper-frame background balls are rejected.
- Shaft-box corners approximate the two shaft ends when several balls share one row. This resolved test4's multi-ball ambiguity.
- Wrist travel in torso units separates a full golf stroke from a ball nudge. The test15 movement at 04:28 produces `nonContactSupported`, not a saved swing.
- Wrist travel is also measured relative to the hips, because image-space travel alone let a golfer walking toward the camera (a leg hiding the ball) pass as a swing. See the [walking regression report](../detector_workbench/validation/reports/2026-09-07-walking-false-positive.md).
- Club-covered samples are unknown, never departure evidence. A covered ball after a rehearsal once counted as departed. Covered here means the club only, not people or other objects.
- Under range floodlights the clubhead blurs through the strike and the object detector loses it, so the club sequence never forms although the ball left. A candidate that fails only the sequence is held up to 2.6 s and rescued if a full-swing pose dip lands within 0.5 s of impact. Every other gate still applies, so raking a ball onto the mat stays rejected.
- When the club hides the ball for most of address and no lock forms, a full-swing pose pattern plus local ball departure and club evidence can recover the shot. This depends on a readable full-swing pose, so it does not cover chips, putts or abbreviated swings.
- Practice capture waits for the contact decision before claiming a pose dip, so one stroke never gets two detection IDs. See the [September 4 regression](../detector_workbench/validation/reports/2026-09-04-duplicate-auto-capture.md).

## Validation result

Live-order Mac replay, same 8 to 16 fps schedule as Capture, CPU plus Neural Engine, practice capture off, all ten reviewed fixtures.

| Result | Measurement |
| --- | --- |
| Reviewed impacts | 54 |
| Matched | 54 |
| Missed | 0 |
| Extra detections | 0 |
| Decision delay after estimated impact | 0.250 to 0.333 real seconds |
| Median decision delay | 0.251 real seconds |
| Analyzed-frame processing | 31.2 ms weighted mean |
| Real movement represented | 2,735.7 seconds |
| Mac wall time | 1,020.1 seconds |
| Aggregate replay speed | 2.68 times real time |

On 2026-09-03 V3 matched 17/19 on six new range recordings (test16–test21), with two misses and one false positive, all in test16. The [evidence reconstruction](../detector_workbench/validation/reports/2026-09-03-v3-evidence-reconstruction.md) fixed both causes without changing thresholds, sampling, weights or labels; the full gate then matched 73/73 with zero extras. See the [baseline and failure analysis](../detector_workbench/validation/reports/2026-09-03-slow-only-v3-results.md).

On 2026-11-07 the floodlight rescue was checked against the gate and Ruari's Nov 6 iPhone range video (`IMG_5895.MOV`, 59 minutes of file time, mostly 8x slow motion). The 12 fps rows approximate the phone, which reached a median of 13 inferences per second during a swing at that session.

| Set | Before | After |
| --- | --- | --- |
| 54 reviewed impacts, 16 fps burst | 54/54, 0 extra | 54/54, 0 extra |
| 54 reviewed impacts, 12 fps burst | 47/54, 0 extra | 54/54, 0 extra |
| 19 unseen-session impacts, 16 fps burst | 19/19, 0 extra | 19/19, 0 extra |
| Nov 6 video, 16 fps burst | 8 shots | 12 shots |
| Nov 6 video, 12 fps burst | 6 shots | 12 shots |

All 12 Nov 6 detections were checked frame by frame as real strikes. The video is unlabelled, so it is not in the gate. See [the Nov 6 range evidence](./evidence/2026-11-06-range-session-missed-swings.md).

Run the gate with `python3 detector_workbench/validation/evaluate_swing_detector_v3.py --build`.

## Untested invariants

Decision behaviour is checked by the replay gate above, not by unit tests.
- A floodlight rescue only adds a detection; it leaves the target lock and decision engine alone, because the golfer may already be addressing the next ball.
- The app never records per-frame object observations; only the evaluator turns them on.

## Limits

All ten original fixtures informed implementation or debugging, so their 54/54 is a regression result rather than held-out generalization evidence. test16 informed the reconstruction, so 73/73 is a regression gate too. The 30 fps portrait clip behind address-occlusion recovery is now a local fixture, not held-out proof.

Deliberate framing changes, people crossing the target, arbitrary occlusion, lighting changes, and practice swings still need independent evaluation.

The Mac replay proves the detector keeps up with live-order input on the development Mac. Camera cadence, heat, frame drops, model latency across devices, rolling-buffer export and real Auto Capture need a physical iPhone. Mac profiling is in [Foundation performance](./FOUNDATION_PERFORMANCE.md).
