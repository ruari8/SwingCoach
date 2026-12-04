# Auto capture cadence

Auto jitter ([issue #28](https://github.com/ruari8/SwingCoach/issues/28)) is resolved for now. On the [October 23 range session](./evidence/2026-10-23-range-session-quiet-rollover.md), 45 of 48 clips were perfectly smooth and the other 3 lost 2–4 source frames each, outside the downswing. The dated investigations are in the [evidence index](./evidence/README.md).

## What is left

Each rolling-file switch at 240 fps still drops about 3 frames. Quiet rollover delays switches until the detector's swing window closes, so drops usually land between swings. Removing encoder handoffs would eliminate them.

The window is a mitigation, not a guarantee:
- The forced rollover counts the chunk's age, not how long the window has been open, so a chunk that reached 20 s just before a swing is forced after about 100 s of open window, which can land in a swing.
- The window signal arrives after inference.
- An address with no ball lock and the hands low does not open the window.

Frame rate, heat and detector load over a long session (30/60/120/240 fps, warm versus cool) are still untested on a phone.

## Collect diagnostics

Auto always writes JSON Lines to `Library/Application Support/CaptureDiagnostics/` in the app container, capped at 48 MiB and rotated. Export soon after a session, before later sessions rotate it away.

Select the session's swings in Library and Export to the Mac. The export carries the videos, `metadata.json` and `capture-diagnostics.jsonl` holding only the process runs that saved a selected Auto swing (tested in `SwingCoachTests/CaptureDiagnosticsExportTests.swift`). Note a jittery clip on the swing before export; notes go into `metadata.json`.

Join each video to the log by `swingID` (the `swing-saved` event), not by filename, because Library export renames files. Then use that event's chunk ID and source range to select camera and writer evidence. Missing log records must be reported as missing, not matched by guesswork.

## Analyze

- `scripts/diagnostics/analyze_auto_cadence.py` reads every decoded frame's presentation time with ffprobe. For renamed Library exports pass `--pattern 'swingcoach_*'`.
- `scripts/diagnostics/check_auto_handoffs.py` checks camera delivery and writer input in a log. Pair it with the clip analysis before accepting a jitter fix.
- `scripts/diagnostics/verify_capture_cadence.py` replays a clip's timestamps through the production Swift counter.

Header frame counts and average frame-rate fields are not substitutes for the decoded presentation sequence. Saved clips play at about 30 fps on a slow-motion timeline, where smooth intervals alternate between 26.667 and 40 ms; neither is a pause.

## Reading the log

- Analysis coalescing in `camera` events is detector workload, not lost recorded frames.
- `dropped_footageLate` (footage camera only) means the feeder fell behind, not the app.
- An extended Auto clip can span several chunks; its event ID names only the first.
- A total callback stall shows as missing periodic events and then a large PTS jump. A crash can lose queued events. The log is not a complete per-frame trace.
- A missed swing with no `detector-candidate` near its time never reached impact; check `detector-state` and `ballLock` around it.
- `scripts/verify.sh capture` uses synthetic capture, so it cannot prove real camera cadence, drop callbacks, heat or pressure reporting.

## Untested invariants

- A blocked disk drops diagnostic events instead of blocking capture.
- Diagnostics hold no frames, audio, Photos identifiers or location.
- Timeline resets start fresh counters and are not reported as frame drops.
