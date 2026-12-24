# Coaching (on the phone)

The app measures each down-the-line swing captured in the app, on the phone, and draws what it measured on the video. One small network (`SwingPoints`) gives body, club and ball at P1–P10, and Vision places and outlines the golfer; plain geometry scores them against tour pros. Release runs offline. Face-on swings, imports and reference swings are skipped. See [range coaching](range-coach/README.md) for spoken recaps, explanations, practice and the optional Debug bridge.

Code is in `SwingCoach/Models/Coaching/`; the views are `SwingCoach/CoachingPlayerViews.swift`, `SwingCoach/SwingCoachingViews.swift` and `SwingCoach/AutoCoachingViews.swift`; screens are in [FRONTEND.md](./FRONTEND.md). Metrics, zones and steps: `CoachingMetricDefinition.all` in `SwingCoach/Models/Coaching/CoachingMetrics.swift`. Feedback rules: `CoachingFeedback.swift`. Camera limits: `CoachingCameraPlacement.swift`.

## Invariants and their tests

All in `SwingCoachTests/`.

- Club checks are judged only when camera placement passes: `SwingCoachingTests/testCameraAboveTheHandsHoldsTheClubChecks`, `SwingCoachingTests/testCameraOnTheHandLineAtHandHeightPassesAndClubChecksAreJudged`
- Unsure placement is not a pass: `SwingCoachingTests/testPlacementThatCannotBeToldIsNotAPass`, `SwingCoachingTests/testASlippedAnkleOrAShakyShaftAtAddressIsNotAPass`
- Held club checks don't count toward the checks a swing needs to be judged: `SwingCoachingTests/testHeldClubChecksDoNotCountTowardEnoughOfTheSwingBeingSeen`
- Held club checks never become a theme, recap or example: `SwingCoachingTests/testHeldClubChecksNeverBecomeAThemeARecapOrAnExample`
- Distance is checked only with lens data: `SwingCoachingTests/testDistanceIsCheckedOnlyWithLensData`
- Chips are measured, not judged, not counted: `SwingCoachingTests/testChipIsMeasuredButNotJudgedOrCountedInThemes`
- Moved camera and unclear positions are not judged: `SwingCoachingTests/testMovedCameraAndUnclearPositionsAreNotJudged`, `SwingCoachingTests/testTooLittleSeenIsNotAGoodSwing`
- A reading far outside its zone is dropped as a slip: `SwingCoachingTests/testReadingFarOutsideTheZoneIsDroppedAsASlip`
- Guides are drawn, never judged: `SwingCoachingTests/testGuidesAreDrawnButNeverJudged`
- Club times out of order or far from the model's are refused: `SwingCoachingTests/testClubTimesThatBreakTheOrderOrSitFarFromTheModelAreRefused`
- A decent swing gets no pointer: `SwingCoachingTests/testDecentSwingGetsNoPointers`
- One fault per swing, its metrics folded: `SwingCoachingTests/testMentionsOneFaultAndFoldsItsMetricsTogether`
- A theme needs four swings and half the session: `SwingCoachingTests/testThemeNeedsHalfTheSessionAndFourSwings`
- Opposite directions are separate; half each way is no theme: `SwingCoachingTests/testOppositeDirectionsOfAMetricAreNotOneTheme`
- A fault seen on few swings doesn't lead one most swings show: `SwingCoachingTests/testAFaultSeenOnFewSwingsDoesNotLeadOneMostSwingsShow`
- A close earlier-in-the-swing theme leads: `SwingCoachingTests/testEarlierFaultLeadsWhenThemesAreClose`
- Feedback stays on the theme: `SwingCoachingTests/testStaysOnTheSessionThemeAndNoticesWhenItIsGone`
- "That's better" needs the theme's metric back in zone: `SwingCoachingTests/testBetterNeedsTheThemeMetricBackInItsZone`
- A swing uses session themes only once every earlier swing is coached: `SwingCoachingTests/testSessionVerdictsJudgeASwingAloneWhileAnEarlierOneIsUncoached`
- Recaps: `SwingCoachingTests/testRecapNamesWhatMostOfTheLastSwingsShared`, `SwingCoachingTests/testRecapWithNothingRepeatingHasNoTheme`
- The coach draws only the fault it names: `SwingCoachingTests/testCoachDrawsOnlyTheFaultItNamesAndNothingOnAGoodSwing`
- Walkthrough: pointer first, then swing order; not judged draws nothing: `CoachingWalkthroughTests/testPointerComesFirstThenOtherFaultsInSwingOrder`, `CoachingWalkthroughTests/testSwingThatIsNotJudgedHasOneStepAndDrawsNothing`
- A first reading leaves the club checks to the clip: `SwingCoachingTests/testLiveReadingLeavesClubChecksToTheClip`
- Tempo never falls back to P1 and needs a coached, known-rate swing: `SwingTempoTests/testReturnsNilWithoutTakeawayStartAndNeverFallsBackToP1`, `SwingTempoTests/testSavedSwingTempoIsDownTheLineKnownRateAndUnexcludedOnly`

## Untested invariants

- Clips are read only while Auto isn't recording; a read in progress when Auto resumes is stopped and goes back to the front of the queue.
- "Measure swings while Auto records" is on by default, so recaps show between swings. It is skipped while the phone is hot: `SwingCoachingTests/testSwingsAreMeasuredWhileAutoRecordsUnlessTurnedOffOrThePhoneIsHot`
- Every Auto swing is queued once it has positions; the swing being looked at goes first.
- A swing deleted while it is being read saves nothing.
- When swings come faster than first readings, only the two newest wait; older ones wait for their clips.
- A first reading end to end: copies, join, then replaced by the clip's reading.
- A stored report with an older version is re-scored from stored evidence without reading the clip.
- A drawing's shapes match its number (checked by eye on the review sheets).

## Where the zones come from

Each zone is the 15th to 85th percentile of 96 tour-pro down-the-line swings (94 since the last checks were added; not refitted for two): the slow-motion `purego1f` Instagram clips in `../detectSwings` that pass the checks a swing here must pass to be judged (74 of 168 don't, mostly clips that open on a waggle). Fitted 15 November 2026. A level counts steps outside what good players do.

What the pros showed:
- They lower the head going back (median −3%) and into impact (−6%). A level head reads as "stays up".
- The lead arm sits about 14° above the shoulder line at the top, not on it.
- Halfway back the butt points inside the ball (−12%); the shaft is 6° flatter coming down than going back.
- At impact the hands are higher (+6%) and further out (+4%) than at address, and the trail knee has moved 4% toward the ball. Normal, not faults.

Limits of the set:
- Takeaway rests on 29 swings, the address plane coming down on 9.
- One zone covers every club. Long against short clubs differ by a fifth to a third of a zone on the club metrics and 1–3 units on body metrics. The split was by club length on screen, which is rough; zones per club need a real club reading.
- Pro clips are noisier than a tripod range clip, and their cameras vary, which widens the club zones.
- The setup checks depend on the club and the pros are mostly drivers, so they are guides. The address plane is a guide because good players' clubheads sit anywhere within a third of body scale of it.

### When the readings moved to one network

On 24 December 2026 body, club and ball moved from Vision's body pose and the YOLO detector to `SwingPoints` (run v12a in detectSwings), and shaft angles to `ShaftStrip` (shaft reader b), which follows the shaft's own pixels. The pro clips were not at hand to refit the zones. Instead both readers ran on the same swings: 87 of Ruari's (7 and 15 November) and 94 from YouTube course videos at 25–30 fps.

- Lead arm at the top reads 5.6° higher on Ruari's and 4.6° on the others'; posture at the top reads 4.6° and 5.3° lower. The shoulders and hips are now marked where they are, about 5% of height lower at the hips. Those two zones moved 5° with them.
- Every other scored check moved less than half a step on Ruari's swings, so its zone stays. On the YouTube swings the old reader found the club too rarely (hands at impact on 13, against 69 now) to compare the club and hand checks.
- Impact against the strike seen in the tracer, 83 swings: 90% within 1.6 frames at 240 fps, as before.
- Tempo reads on 80 of the 87 instead of 66, the club at delivery on 84 instead of 40. The session keeps the same three themes.
- The limits of the pro set above still hold. Refit every zone with this reader when the pro clips are at hand.

On the phone (iPhone 17, optimised build, 24 December 2026): 0.8–1.0 s for two clips Auto had just saved, 2.5–3.6 s for three saved range clips of the same length (3.9 s on average before; why they are slower is not known), and 4.3 s for an old Library swing with the networks still to load. The first reading during Auto takes 0.4 s (1.0–1.3 s before), 2.0 s on the first swing while they load. Three swings through Auto dropped no frames.

The network needs to know where the golfer stands, so Auto still finds the ball and golfer with YOLO.

## Camera placement

A club check from down the line is a flat picture of a 3D direction, so it moves with where the camera stands. Body checks don't. So club checks are held unless the camera, read off the address frame, passes.

The line reading is the weak one: the ankle line is followed five to ten times its own length, so a small ankle slip grows with it. Past 3–4 m it goes unsure and the club checks are held. Past about 6 m, with lens data, the camera reads as too far whatever the stance.

What it assumes, and can't check:
- The phone is upright. A 5° tilt reads as a camera about 25 cm higher or lower. Tilt isn't recorded.
- The feet are square to the target line.
- These are positions in a picture. Nothing here is a distance in metres.

The hand line at hand height is the convention this app holds to, not a measured truth. Passing swings are comparable with each other; which camera is right is not shown.

Not measured, and not claimed: clubface, shaft at the top (hidden behind the head from down the line), impact quality, ball flight, anything in 3D.

## What the golfer is told

A golfer already overthinks, so the rules lean toward saying less: one fault a swing, a theme only when it repeats, and nothing when the swing is good. Titles say what the swing did, in the past tense, never as an instruction.

The 3.5 good-swing bar was set against the pros: 79 of 94 judged pro swings (84%) read "good swing", and as sessions the pros produce no theme (before the camera hold). On the four range sessions, with club checks held, 106 of 151 judged swings (70%) are good alone; judged in order with themes, 78 are good or "that's better" and 73 get a pointer, nearly all the session's theme again. That is a lot of repeats, so the camera screen defaults to a recap every five swings rather than a verdict each swing.

Themes are ranked by their share of the session's judged swings, not of the swings where they could be seen. Ranked the old way, 15 Nov led with a club fault known from 11 of 22 swings over a body fault on 36 of 48, and two random halves of the session named the same lead 16% of the time; ranked this way, 57%. The other sessions keep theirs, but for 6 Nov, which led with 5 of 6 swings over 24 of 29 (21 Dec 2026, 2,000 splits a session).

Themes that occur together are shown in swing order as "seen together": co-occurrence, not cause. Off a walkthrough step nothing is drawn, so a drawing never sits on a frame it wasn't measured on.

## Tempo

Code: `SwingCoach/Models/SwingPositions/SwingTempo.swift`.

P4 stays on the position model's 33 ms grid. On 106 of Ruari's swings from sessions the model had not seen, 98% land within one slot (22 December 2026, `tcn_body_v3`; answers marked from 30 fps strips by a vision model, `event_model/label_llm.py` in detectSwings). It is still hard to see: from down the line the clubhead hides behind the hands and head at the top, and on real clips wrist-height peaks came 12–113 ms before the club finished loading. The trend's thresholds sit above that one-slot noise, and halves need 3 swings each so one 2-slot miss doesn't move a median.

Tempo needs P1 to fall while the club is still. With `tcn_body_v3` it reads on 52 of 80 range swings, up from 33 with the model before it.

Takeaway start noise: on 19 real 240 fps swings with a detected address clubhead, address jitter had a median of 0.38% and a 90th percentile of 0.87% of body scale, under the 1.1% still band.

Mac harness, two 240 fps range sessions:
- 15 Nov 2026: 43 of 52 with confident tempo, median 2.8:1 (768 / 280 ms), steady.
- 7 Nov 2026: 29 of 35, median 3.2:1 (915 / 284 ms), steady.
- 7 of 79 judged swings got no tempo: 3 had no clubhead at address, 4 no clear still-then-moving departure.

## Club timing

The position model reads body pose, so P2, P6 and P7 land a frame or two off at 30 fps, a long way for a clubhead. Coaching re-times them off the club track (`CoachingCheckpointTiming.swift`). On 15 November P2 moved 11–20 frames later (240 fps), P6 2–10 earlier, P7 up to 8 either way. Without it, that session read "clubhead well outside the hands" on 26 of 39 swings: the early P2 frame, not the swing.

At P2 and P6 the shaft points at the camera, so it often can't be read and the reading leans on the track. These are the least reliable readings.

## Checked so far

On a Mac, with the app's code, on range sessions exported from the phone. Club themes count only passing-camera swings (26 Nov 2026).

| Session | Swings | What kept happening (swings, median level) |
| --- | --- | --- |
| 23 Oct | 48 | Trail knee out toward the ball (38 of 43, 3) |
| 6 Nov | 35 | Clubhead inside the hands (5 of 6, 7); trail knee out (24 of 29, 3) |
| 7 Nov | 35 | Clubhead inside the hands (20 of 20, 5); trail knee out (28 of 31, 3); shaft outside the ball halfway back (17 of 23, 2); steepened coming down (13 of 23, 2) |
| 15 Nov | 52 | Clubhead inside the hands (11 of 22, 5); head stays up (36 of 48, 3); shaft outside the ball halfway back (16 of 25, 3) |

Not judged across these 170: 11 short swings, 3 moved cameras, 5 unclear.

The body readings (trail knee, hip depth, head height and posture at impact) held across four sessions, both clubs and anywhere in the frame. The club readings changed session to session, and on 15 November flipped from in zone to well out mid-session, where the golfer's place in the frame changed. That is why club checks are held.

Camera placement on all 170 swings:

| | 23 Oct | 6 Nov | 7 Nov | 15 Nov |
| --- | --- | --- | --- | --- |
| Good | 0 | 6 | 24 | 25 |
| Off | 46 too high | 27 too high | 8 too high | 10 too low, 1 off line |
| Unsure | 2 | 2 | 3 | 16 |
| Camera vs hands | 16–26% above | 12–37% above | 7–19% above | 10–23% below, then −3 to +7% |

Height held to a percent or two swing to swing; the line spread 5–15% and decided nothing. Unsure swings were mostly short clubs (feet close in the picture).

Passing swings agree; held ones drifted. Medians, long club (address posture under 26°) and short:

| | Takeaway | Halfway back | Transition |
| --- | --- | --- | --- |
| 6 Nov long, pass (6) | −27% | | |
| 7 Nov long, pass (19) | −21% | +12% | +10° |
| 15 Nov long, pass (11) | −20% | +18% | +12° |
| 7 Nov short, pass (4) | | +12% | +8° |
| 15 Nov short, pass (14) | | +9% | +6° |
| 23 Oct long, too high (17) | +4% | −10% | −2° |
| 23 Oct short, too high (26) | +7% | 0% | 0° |
| 15 Nov long, too low (8) | +10% | −4% | 0° |

From a passing camera three sessions give the same long-club swing within a step; from a camera 20% off, the same golfer reads in zone. Not checked: the distance limit (no lens data yet), a tilted phone, a surer line for short clubs. Check a new theme against the review sheets before trusting it.

### The first reading during Auto

The first reading has body checks only. Against the full clip with the one network (24 December 2026, Mac simulation of the copies, `COACH_MODE=live`, 87 swings of 7 and 15 November): every body check is within one level on 98–100% of swings, where the old reader managed 86–100%, and standing up through impact is the body theme from both.

- With the old reader club readings didn't hold on the copies: on 15 Nov takeaway moved a step and made a theme the clip didn't have. So club checks wait for the clip. The new reader hasn't been tried on them.
- A swing's verdict can still change when the clip arrives, mostly club faults added.

### On the phone

iPhone 17, iOS 27.2.1, Debug `d75f001`, 16 Nov 2026 ([#72](https://github.com/ruari8/SwingCoach/issues/72)). Range footage through Auto via the footage camera (`scripts/verify.sh footage`), two videos of 3 swings, setting off then on.

- All swings saved; positions 0.78–0.81 s after impact; no pool drops; detector 34–42 ms mean; first reading 1.0–1.3 s (2.6 s on the first swing while models load). The first reading cost nothing measurable.
- Thermal reached "fair" once, on the fourth run in a row. Heat in a long session needs the range.
- A saved clip takes 8.8 s (median of 76; 6.0–11.5 s; 3.5 s on an M-series Mac), 5.5 s of it following the club.
- Since then the clip is read by two club lanes with the position frames beside them. On a Mac that is 1.85 s a swing instead of 3.4 s, 58 MB more memory at the peak, and the same evidence to the last digit on all 170 range swings (21 Dec 2026). On the phone (22 Dec 2026, optimised build, cool): 3.6 s a swing instead of 7.0 s.
- Reading all 52 swings of 15 Nov took 7.7 minutes, memory 460–535 MB. Same body theme as the Mac.
- Not checked: a real camera at the range, a read in progress when Auto resumes, reading clips beside the camera.

## Checking a change

`scripts/verify.sh coaching`. To see numbers and drawings on real swings: `detector_workbench/validation/coaching/run.sh <clips-folder> <out-dir>`, then open `<out-dir>/review/index.html`.

## Next

- Tell the golfer at the tripod when placement fails; record phone tilt; check the distance limit on lens-data swings.
- Refit every zone on the pro clips with `SwingPoints`. It also names the club (wood, iron or putter), which zones per club could use.
- The clubhead trail on real range footage (seen only on the fixture's synthetic track).
- Face-on metrics and range validation of speech and drills.
