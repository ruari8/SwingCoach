# SwingCoach

iPhone golf app (SwiftUI): Auto captures swings, the library keeps them, and down-the-line swings are coached on the phone. No backend.

## Before calling a change done

Run `scripts/verify.sh changed`. It picks the checks that can observe your files, runs them on a disposable Simulator, and prints notes for what only a phone or a hand-driven run can prove. Run it in the background; it takes minutes. When it reports a file as unrouted, write a focused XCUITest for the behaviour. The `verify-swingcoach` skill covers the Simulator's limits and the phone.

One Simulator at a time on this Mac: Ruari hears and feels test runs.

## Judgment the checks can't make

- Confidence is part of every result. When it is low, say so or show nothing; never draw or state a number you can't stand behind.
- No calibrated 3D, clubface, impact-quality, ball-flight or causal claims: coaching measures 2D positions from one camera.
- Simulator and Mac results don't prove camera, frame cadence, detection timing, heat or speed on the phone. Say which claims are unverified.
- Never touch Ruari's phone without asking first; use `scripts/phone.sh`.
- If a change contradicts a doc's stated intent or a dated record, update that doc in the same change.

## Where to read more

- [docs/README.md](docs/README.md): design intent, limits and measured results by area.
- [GLOSSARY.md](GLOSSARY.md): the words to use.
- Issues are GitHub issues on `ruari8/SwingCoach`; tracker and triage conventions are in `docs/agents/`.
- UI design iterations: [docs/UI_PLAYGROUND.md](docs/UI_PLAYGROUND.md).
- zsh on macOS: quote globs in flags (`--include='*.py'`); there is no `timeout` command.
