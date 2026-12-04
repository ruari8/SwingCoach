# Foundation app performance

Local Library work and the detector used by Capture and Trim/import ([issue #14](https://github.com/ruari8/SwingCoach/issues/14)). The profiling scripts are `scripts/profile_library.py`, `scripts/profile_tensor_decode.py` and `scripts/profile_detector.py`.

## Measured changes, 2026-09-05

Baseline source `f1854d5`. Optimized Swift on this Mac or its Simulator; these are not phone frame-rate, battery, heat or UI-latency results.

| Operation | Before median | After median | Verification |
| --- | ---: | ---: | --- |
| Delete 50 of 100 library entries | 19.019 ms | 0.327 ms | Three runs, saved metadata checked |
| Delete 100 of 1,000 entries | 358.285 ms | 2.570 ms | Three runs, saved metadata checked |
| Delete 100 of 5,000 entries | 1,730.620 ms | 15.890 ms | Three runs, saved metadata checked |
| V3 replay, `test2.mp4`, full short clip | 1.796 s | 1.026 s | Three runs per version; 179 decoded / 65 processed frames |
| V3 replay, `test7.mp4`, first 60 seconds | 21.479 s | 13.666 s | Three runs per version; 1,801 decoded / 542 processed frames |

Library deletion now saves once per selection instead of once per removed swing. Library-only deletion never touches Photos originals; `scripts/verify.sh library` checks both.

Detector output parsing resolves tensor strides and storage type once per output instead of per scalar. On a synthetic 18,900-prediction tensor, parsing fell from about 10.2 ms to 0.05–0.06 ms. Every compared run returned identical swing timestamps, confidences and frame counts. Baseline session replay varied from 17.8 to 23.2 s, so the medians are local measurements, not a speed guarantee. Two footage comparisons are not a rerun of the labelled corpus.

## Reading the numbers

Do not infer phone throughput from Mac timings, and do not compare benchmark runs that ran at the same time. Detector profiling includes the evaluator's debug trace recording.

In the two replay samples, model and detector processing dominate sample-read waiting. That does not rule out decoder CPU, memory pressure or latency on longer or high-resolution phone imports.

Favouriting still rewrites the collection on the main thread: about 3 ms at 1,000 records and 15 ms at 5,000. Local copies of 1 and 128 MiB took under 1 ms on the Mac-hosted Simulator, which says nothing about phone storage because of APFS cloning. Moving persistence or import copies off the main thread needs phone measurements and an ordering and durability design first.

## Generated fixtures

UI tests use short generated moving-pattern videos (`SyntheticVideo` in `SwingCoach/Models/UITestFixture.swift`). They exercise playback, filtering, review gestures, orientation, deletion and persistence without private recordings or Photos. They cannot validate swing recognition or coaching; use reviewed real golf footage for those.

## Next gate

Physical-iPhone import and live Capture: UI stalls, analyzed FPS, dropped frames, memory and heat. Then the full labelled replay corpus before any broader detector accuracy claim.
