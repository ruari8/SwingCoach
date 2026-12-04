# Swing positions (P1–P10)

During Auto, the app finds the ten swing positions on the phone from live camera frames, about 0.8 s after impact, and stores them on the swing. When the live run can't finish, it reads the saved clip instead. Down-the-line clips only; face-on clips and imports are skipped. Code: `SwingCoach/Models/SwingPositions/`. Model: `tcn_vision_v2` from `../detectSwings/event_model` (Apple Vision pose in, one score per frame per position out, decoded in order).

Only the detector's swing window is read, 1.6 s before impact to 0.8 s after. The model works in real time, so a clip needs the slow-motion factor recorded at save time; clips without it get no positions.

Coaching later re-times P2, P6 and P7 off the club track and records takeaway start. See [COACHING.md](./COACHING.md#club-timing).

## Accuracy

Measured on the frozen bench in detectSwings: 106 of Ruari's range clips, never trained on.

| Position | P1 | P2 | P3 | P4 | P5 | P6 | P7 | P8 | P9 | P10 | All |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Within ±1 frame at 30 fps | 60% | 69% | 84% | 79% | 96% | 97% | 98% | 84% | 56% | 46% | 77% |

Within ±2 frames: 90% overall. One frame at 30 fps is 33 ms of real time, about 8 frames of a 240 fps clip.

P1 comes out 1.4 frames late and P10 1.8 frames early on average; the analyzer removes both offsets. Address and finish are fuzzy to label, so treat those two as rough.

## Choices and their evidence

Checked on the frozen bench before building:
- One pose call per 30 fps slot, not per frame. Measuring joint velocity between slots scores the same as between source frames (77% / 90%).
- Separate pose calls rather than reusing the live detector's pose. Fed the detector's 16 fps pose, the model scores 75% / 88%; at 8 fps, 59% / 83%.
- Frames are chosen by presentation time, not frame index, because the index drifts when frames are dropped. On two range clips the two disagree by at most one slot.
- The live path makes its own small copy of each frame (480 wide) and returns the camera buffer at once, so it never holds camera buffers.

When the live window has a hole, a stale recording, or no result in time, the app falls back to the saved clip. Window coverage is tested in `SwingCoachTests/LiveSwingPosesTests.swift`.

## Untested invariants

- No live result 3 s after the swing was declared falls back to the saved clip, without waiting behind pose calls.
- A body in fewer than half the slots stores nothing ("no golfer").
- A failed pose-model load copies nothing and logs the failure.

## Timing

iPhone 17, Oct 30, 2026, test13–test15 through the footage camera.

Live path: positions ready 0.78–0.81 s after impact on every run. Pose on the swing's 72 copies (about 0.4 s) runs while the last 0.52 s after declaration is still being recorded. The copies take about 17–26 MB.

Saved-clip fallback (test15, Photos off): about 2.8 s after impact.

| Step | Seconds |
| --- | --- |
| Record the 0.8 s after impact (declared 0.28 s after impact) | 0.80 |
| Seal the recording and export the clip | 0.2 |
| Thumbnail and library save | 0.3–0.9 |
| Decode about 576 frames | 0.7–1.3 |
| Pose on 72 of them (about 7 ms each) | 0.5 |
| Position model | 0.003 |

Decoding, not pose, is the largest step. The export sometimes stalls for 5–14 s with Photos on or off; the likely cause is the phone's own background video work competing for the encoder. Unconfirmed.

On an M-series Mac, a 2.9 s driver swing at 240 fps takes about 1.1 s (87 pose calls); the model takes about 1 ms.

### Speed experiments

Three swings per run, thermal state "serious" for most runs:

| Configuration | Ready after impact |
| --- | --- |
| Saved clip, `utility` priority | 2.8–3.5 s |
| `userInitiated` | 2.7–2.8 s |
| Early clip + `userInitiated` + prewarm | 2.6–2.8 s |
| Early source + `userInitiated` + prewarm | 2.5–2.7 s |
| Live pose or live copy, widths 480, 960 and full size | 0.78–0.81 s |
| Live, window ends 0.7 s after impact | 0.68–0.71 s |

The priority, prewarm and early-start options were removed because they gained little. Live and saved-clip positions differ by 3 frames on average (240 fps); both pick from a grid of one frame in 8 with different starts, so a gap under 8 frames is grid offset, not error. The saved-clip path also moves by one slot between runs of the same footage. Width did not change positions. Ending the window 0.6 or 0.5 s after impact moved P10 early by 7–22 frames; 0.7 s moved it by 15 frames once in six swings.

Guard metrics stayed level with live pose on: footage frames dropped late 14–32 per 17,100 (control 12–29), recorded-frame gaps 5–10 per run, detector inference 34–37 ms (control 37 ms). One copy run showed 6 out-of-buffer drops; the others none.

Heat and load, width 480, back to back from a cool phone, plugged in, Instruments Power Profiler attached:

| Run | Footage | Ready after impact | App CPU energy impact | Thermal state |
| --- | --- | --- | --- | --- |
| Off (saved clip) | test14, 3.4 min, 3 swings | 2.4–3.3 s | 4.2 | nominal |
| Live copy | test14 | 0.78–0.80 s | 4.0 | nominal |
| Live pose (every frame) | test14 | 0.78–0.80 s | 8.4 | nominal, fair after 50 s |
| Live copy | test13, 5.8 min, 6 swings | 0.78–0.81 s | 4.1 | started serious (after pose), fair after 4.3 min |
| Off (saved clip) | test13 | 2.5–3.2 s | 4.3 | fair |

Copy mode costs the same as no live pose; posing every frame doubles CPU energy and was the only run that raised the thermal state, which is why pose waits for a declared swing. All five runs had 0 out-of-buffer drops and 48–131 late footage frames, clustered in the first second and about 1.5 s after each swing, likely the footage decoder competing with export. Instruments shows no GPU impact and doesn't show Neural Engine use. The footage camera decodes video on the phone, so a real camera session at the range still has to confirm cadence and heat.

## Simulator

Vision body pose fails in the iOS 26.3 Simulator ("Unable to setup request in VNDetectHumanBodyPoseRequest"), so Simulator runs always end in "Swing positions could not be found". Check results with the Mac harness or a phone.

## Checking a model change

`detector_workbench/validation/swing_positions/harness.swift` runs the app's analyzer on a Mac; `parity.py` reruns the training pipeline on the same clips and prints slot differences (usage in its header).

```bash
W=detector_workbench/validation/swing_positions
xcrun coremlcompiler compile SwingCoach/MLModels/SwingPositionTCN.mlpackage /tmp/sp/
swiftc -O -parse-as-library -o /tmp/sp/harness \
  SwingCoach/Models/SwingPositions/SwingPositions.swift \
  SwingCoach/Models/SwingPositions/SwingPositionAnalyzer.swift $W/harness.swift
/tmp/sp/harness /tmp/sp/SwingPositionTCN.mlmodelc 8 /tmp/sp clip1.mp4 clip2.mp4
```

Expect differences of 0 or ±1 slot from frame choice. Larger differences mean the features or the model export changed. After exporting a new model, bump `SwingPositions.currentModel` so stored results recompute, and update the P1/P10 offsets and the accuracy table here. A run with club channels (`tcn_vision_club_v1`) also needs the club segmentation model on the same frames; the feature builder writes zeros there today.

## Possible improvements

- P5–P7 accuracy. These can land 1–5 frames (240 fps) off. One idea: after the model picks a slot, search the 240 fps frames around it for the exact moment using club-shaft angle or hand position. Check P5–P7 against hand labels on range clips before building it.
- Speed. Ending the window sooner than 0.8 s after impact moves P10 early; see [Speed experiments](#speed-experiments).
- Live path at the range. The footage-camera runs hold up on a desk; a real-camera session still has to confirm heat and buffer drops.
