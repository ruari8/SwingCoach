# Docs

Design intent, limits and measured results that the code cannot say. What the code does is in the code; `scripts/lint_repo.py` keeps every link and path here pointing at something real.

## App

- [Frontend](./FRONTEND.md): what the screens are for, and their invariants
- [Coaching](./COACHING.md): why the metrics and verdicts are shaped as they are, and what has been checked
- [Swing positions](./SWING_POSITIONS.md): P1–P10 on the phone, accuracy and timing
- [Swing detector V3](./SWING_DETECTOR_V3.md): what a saved swing must establish, validation and limits
- [Footage camera](./FOOTAGE_CAMERA.md): recorded video through Auto in place of the camera
- [Auto capture cadence](./AUTO_CAPTURE_CADENCE.md): collecting and reading capture diagnostics
- [iOS console diagnostics](./IOS_CONSOLE_DIAGNOSTICS.md): which framework messages matter
- [Foundation performance](./FOUNDATION_PERFORMANCE.md): measured library and playback costs
- [UI playground](./UI_PLAYGROUND.md): design iterations and the browser Simulator mirror

## Product

- [Market](./MARKET.md)
- [Out of scope](./OUT_OF_SCOPE.md)
- [Decisions](./adr/): [0002 all coaching on device](./adr/0002-all-coaching-on-device.md) supersedes [0001](./adr/0001-hybrid-on-device-and-api-coaching.md)

## Records

- [Evidence index](./evidence/README.md): dated phone and range investigations
- [Coaching knowledge library](./coaching-knowledge/README.md)
- Research: [real-time detection evidence](./research/swing-detector-realtime-evidence.md), [annotation notes](./research/swing-annotation-notes.md), [Dom Caminiti reference](./research/domcaminiti-video-annotation-reference.md)
- [Agent conventions](./agents/): issue tracker, triage labels, domain docs (read by the issue and triage skills)
