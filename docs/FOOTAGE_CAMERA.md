# Footage camera

DEBUG builds can replace the back camera with recorded video, fed in where camera frames enter, so detection, the rolling recorder, Auto save, swing positions and the diagnostics log run as at the range. This lets Auto be tested from a desk, on the Simulator or a phone. Launch options and pacing are in the header of `SwingCoach/Models/FootageCamera.swift`.

## Why two pacings

Every frame (Simulator default) gives the app a perfect stream and plays slower when the machine can't keep up, so the detector still samples at its full rate. Wall-clock timings mean nothing in this mode.

Real time (phone default) behaves like the camera, drops included. On a phone, drops are real findings. On the Simulator they mostly measure the Simulator: with no Neural Engine, a detector check takes 160–230 ms against about 36 ms on an iPhone 17.

Read `footageLate` drops separately from `outOfBuffers`: they mean the feeder fell behind, not the app. The pool of 15 buffers is an assumption; the camera's real pool size isn't documented.

## What it doesn't cover

- Camera hardware: exposure, focus, stabilization, rotation and sound.
- Extra load: decoding footage and copying frames costs CPU and memory bandwidth a real camera doesn't, so a phone run is slightly harsher than the range.
- Heat: a phone on a desk and charger stays cooler than one in the sun.
- Simulator: Vision body pose fails because the Simulator's iOS lacks the pose model's weights, so the detector sees no golfer and swing positions fail. Its timings and drop counts say nothing about a phone.

## Keeping range footage

DEBUG Settings has Keep Auto recordings, which moves each finished rolling recording to `Documents/KeptRecordings/` instead of discarding it. That is about 22 GB an hour at 240 fps; the folder is excluded from iCloud backup. Replay a folder with `-footage-camera KeptRecordings/<folder>`.

## Untested invariants

- Clips saved while the footage camera is on never go to Photos without `-footage-camera-photos`.
- A failed keep move leaves the recording in tmp rather than deleting it.

## Checks

`scripts/verify.sh footage` replays labelled footage (test15 by default) on a disposable Simulator. It runs only on request because it needs the private `.detectorTestV3/` videos.

Simulator run, test15 (Oct 27, 2026):
- Saves: 3/3 labelled swings saved, 1.7–1.9 s after each impact, including the clip's 0.8 s after impact.
- Detector: reached an impact candidate within 1 s of all 3 labels but accepted none, because Vision found no golfer.
- Frames: 66% delivered (11,278); 4,610 skipped by a feeder running behind and 1,234 pool drops. This is the Simulator running YOLO on its CPU, not phone behaviour.
- Swing positions: failed on all 3 with "no golfer", as expected.

On a phone, copy the footage into the app's Documents and launch without `-footage-camera-impacts`, since Vision pose runs there. Install with `scripts/phone.sh run`, then relaunch with the footage:

```bash
xcrun devicectl device process launch --device 00008150-001838EE36F8401C --terminate-existing \
  Pear.ai.SwingCoach -footage-camera test15.mp4 -footage-camera-time-scale 8
```

Frame drops, detector timing and `swing-positions` timings from a phone run are real measurements.
