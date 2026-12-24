# Measuring swings while Auto records: heat and dropped frames

PR: [#110](https://github.com/ruari8/SwingCoach/pull/110).

Status: measured. "Measure swings while Auto records" is now on by default, and is skipped while the phone is hot.

## Answer

Measuring during Auto did not heat the phone to the point where it would be skipped, and dropped no frames around a swing. A swing's first reading is ready about 0.9 s after its positions.

## Long run on the phone, 22 Dec 2026

An iPhone 17 (iPhone18,3), optimised build, replayed the 6 Nov range session (240 fps, `-footage-camera`, looped) through Auto for 22 minutes with measuring on. It was plugged in, and already warm from the tests before it.

| | Result |
| --- | --- |
| Swings saved | 27, each with a first reading |
| Reading a swing | mean 0.94 s, longest 1.15 s |
| Positions | mean 0.63 s, longest 0.66 s |
| Frames delivered | 317,014 |
| Frames late | 81, in one burst |
| Thermal state | fair in all 260 readings, from the first to the last |
| Memory | 380 MB for most of the run, 587 MB at most, no growth |
| Detector | 44 ms at the start, no slower at the end |

The burst was a third of a second, with the golfer at address, with no file switch, save or reading in progress. Its cause was not found.

## Heat at the range

Auto's own diagnostics from the four range sessions hold 9,370 readings of the thermal state with the real camera running, 38 to 41 minutes each. **All 9,370 are nominal**, the coolest state. The camera's own pressure level was nominal in all but 2. Measuring was off in those sessions.

| Session | Camera on | Thermal state |
| --- | --- | --- |
| 23 Oct | 39 min | nominal, 2,325 of 2,325 |
| 6 Nov | 40 min | nominal, 2,363 of 2,363 |
| 7 Nov | 41 min | nominal, 2,430 of 2,430 |
| 15 Nov | 38 min | nominal, 2,252 of 2,252 |

## What this doesn't show

- The long run had no live camera, which makes heat of its own. The range sessions had the camera but no measuring. No run has had both for this long.
- All four sessions were in autumn. Summer sun is not covered.
- If either pushes the phone to serious, measuring stops and the swing is read from its clip after Auto, as before this change: `SwingCoachingTests/testSwingsAreMeasuredWhileAutoRecordsUnlessTurnedOffOrThePhoneIsHot`.
