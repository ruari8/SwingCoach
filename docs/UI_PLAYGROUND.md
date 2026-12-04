# UI playground and browser Simulator

Ruari reviews native iOS UI by watching a live Simulator. In T3 Code, open it in the Device panel (`device_list`, then `device_open`); elsewhere use the browser mirror below. The playground is a maintained tool on main: extend it across tasks rather than starting new studies elsewhere. Its simulated state resets on relaunch.

## Open it

Needs macOS with Xcode, an iOS 26+ Simulator runtime, Node/npm, Python 3 and ffmpeg.

```bash
./playgrounds/ui/run.sh                 # build, create an iPhone 17 Simulator, install, mirror
./playgrounds/ui/run.sh native <UDID>   # use a Simulator you own; it is kept on exit
```

Open the URL the mirror prints and keep the terminal running. Ctrl-C removes only a Simulator the launcher created. There is no hot reload: re-run after editing. Other modes: `build`, `web [port]`, `mirror <UDID>`.

The Debug tab switches between native layouts 1 and 5 and between Auto, Manual idle and Manual recording. Recording and detection are simulated. Library and Trim are placeholders; the study's Coach tab is left over from before the app's Coach tab was removed and stands for nothing in the app.

To mirror the real app instead, build and launch it with the verification workflow and run `./scripts/mirror-ios-simulator.sh <UDID>` on a Simulator owned by the current task. Check that a real frame renders and a control responds before calling the preview ready.

Simulator UI evidence does not prove camera frame rate, live detector accuracy or Photos behaviour on a phone. For landscape XCTest screenshots use `XCUIScreen.main.screenshot()`; `app.screenshot()` crops the rotated app.

## Coaching flows

`playgrounds/ui/web/coaching.html` is a clickable phone-sized mock of coaching on real swings: one swing in Auto, a recap every few swings, and a session review at home. It draws the real coaching output. The three flows exist in the app in a simpler form; the drill ideas are mock only, and the page says so. See [COACHING.md](./COACHING.md).

It needs local media that is not in git. Coach a folder of clips with the harness, then copy the result in (each `label=folder` becomes a session):

```bash
detector_workbench/validation/coaching/run.sh ~/Downloads/15:11_range_session /tmp/coaching-1511 --limit 0
tools/venv/bin/python playgrounds/ui/coaching-media.py range-2026-11-15=/tmp/coaching-1511
open playgrounds/ui/web/coaching.html
```

## Other studies

- `playgrounds/ui/web/positions.html`: the accepted P1–P10 player (pose strip, Balanced scrubber, foldable tool rail). It needs private frames in `playgrounds/ui/media/positions/`.
- `playgrounds/ui/web/positions-scrub-lab.html`: the scrubber-spacing lab behind the Balanced choice.
- `./playgrounds/ui/run.sh web` serves the original five web concepts. It is historical; the native study is the reference for Apple's real controls and materials.

`playgrounds/ui/media/` holds optional private media and stays out of Git. A clean checkout runs with a neutral camera background and generated playback patterns.

## Accepted Capture direction, September 2026

Native layout 1 was chosen after comparing five web concepts and native layouts 1 and 5. Keep most of the screen for the camera and keep Apple's native tab bar. Auto comes before Manual and is the default. Manual recording replaces the top settings with a system-font timer; detection status sits bottom left. Auto uses a red active dot and a saved-swing shortcut bottom right. Saved swings use the shared player with Done and delete controls.

Keep simulated state explicit in future studies. Record accepted decisions in the ticket and in [FRONTEND.md](./FRONTEND.md).
