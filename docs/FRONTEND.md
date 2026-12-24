# Frontend (iOS)

The app is SwiftUI in [SwingCoach/](../SwingCoach), with two tabs, Library and Capture, and a DEBUG-only Replay Debug tab. Capture, library and coaching run on the phone. Debug can request optional wording from a local bridge. Layout, copy, settings and sizes live in the code; shared look tokens are in [Theme.swift](../SwingCoach/Theme.swift). This page keeps what the code can't say: why, the rules, and what is unproven. For design iterations, use the UI playground in `playgrounds/ui/`.

## Capture serves a phone on a tripod

The golfer sets the phone up, walks away, and hits balls. Everything on Capture follows from that.

- The live picture comes first. No status panel covers the viewfinder; controls and the one status line sit at the edges and read from a step away.
- Auto is the product. It arms as soon as Capture shows, with no start button. Manual capture is a setting, off by default, so Capture normally has no mode switch.
- Auto never interrupts the session once the golfer has walked off. It does not stop their music, the phone does not auto-lock while it is armed, and the Photos prompt is asked when Auto arms, not after the first save.
- Auto records video only. Clip playback mixes with other apps' audio, so reviewing a swing doesn't stop the golfer's music.
- Opening review stops the camera entirely: no camera light, no encode or model load, and no detections while the golfer is watching. Closing review starts a fresh detector timeline.
- An Auto session lasts a range visit. Leaving Capture and coming back within 30 idle minutes continues it.
- Saved-video cadence beats detector freshness. Model inference coalesces to the newest frame so it can never block the capture delegate. Rolling chunks roll over in a quiet moment between swings when they can, which makes dropped frames likely, not certain, to fall outside a swing.

## Detection is unvalidated on real ranges

`SwingDetectorV3` is conservative and every detected range is editable in Trim. It has not been validated on range sessions, so anything not yet checked on a phone ships off by default: practice-swing capture and Manual's sound recording. Ball or patch motion alone can create a candidate but must never save a clip. Replay Debug exists to tune the detector on saved long sessions without recording fresh ones; it is not an import path.

Trim saves clips as down the line. Face-on stays in the data model but isn't offered as an equal capture path.

## Library

The Library is Photos-like: square tiles, pinch to change columns, slide to select. A session is a run of swings on one day with no gap over 30 minutes, so a warm-up and a later round split. Once a swing has positions its picture is the impact frame, because address frames all look alike at tile size. It is the exact frame: the nearest keyframe can be anywhere from address to follow-through. Reading it decodes the clip, so each poster is read once and kept in Caches.

A session shows its coaching where it is listed: what kept happening, how many swings were good, and a bar a swing in the order hit. Each coached tile has its verdict's badge and its number in the session, and that number is the one in the player and the review. All of it is one value, `CoachingSessionSummary`, so the counts cannot disagree. Nothing is measured to show it: a session nobody has reviewed shows no result.

Photos access may be limited or denied, and the Library must still behave. With limited access it never prunes swings that are just outside the allowed set, and clips kept only in the app work without Photos at all.

## Coaching observations and optional practice

Coaching reads one down-the-line camera and measures 2D positions. Findings describe what the swing did. [Range coaching](range-coach/README.md) separates these observations from an optional rehearsal and a three-swing check. Details and the metric table are in [COACHING.md](./COACHING.md).

- Findings are past tense and say what happened ("Head stayed high at impact"). A finding never reads as an instruction, and the words carry the meaning without the badge.
- Each finding has one name on screen at a time. Only the current step's finding is drawn.
- The red, amber and green level colours mean coaching level only.
- Level badges are shapes, not numbers: a tick, "!", "!!", or a dash. A number would read as a count, and the shape keeps amber and red apart without colour.
- Nothing off the walkthrough may read as a verdict on the frame shown. Off a step, the folded coaching line says where it goes; the transport row names the frame's position.
- Uncertainty is said, not hidden. A swing or check that isn't judged says why when the reason is known (short swing, camera moved, camera too high, no reading). Low-confidence positions are marked wherever they appear.
- A position has one name everywhere, "Halfway back (P3)", so the strip, the card and Swing Info agree.
- On a walkthrough stop the tool rail starts folded, so the finding gets more of the video.
- The position timeline spaces positions by the square root of each stretch, so the short downswing opens up without the follow-through collapsing.

## The player

Library review is the reference layout; Auto review shares it. The chrome stays fixed while the video pages under it, so controls never swim during a swipe and always act on the selected swing. A flick moves exactly one swing. Swipes stay inside the collection the swing was opened from, in the order it had when opened.

What belongs to a swing persists with it: drawn lines, positions, the star and the coaching report are saved per swing and shared by Library and Auto review, since both show the same clip. What belongs to one viewing does not: playhead, speed, the controls lock and the coaching layers reset when review closes, so each review starts clean. The tool rail's side, its fold state and the positions strip are app-wide preferences, not per swing.

## The shot tracer

A red line follows the ball on down-the-line swings: solid where the ball was seen, dashed where the rest of the flight was worked out. It is a picture of the shot, not a measurement, so no distance or speed is shown. Code: `SwingCoach/Models/ShotTracer/`, `SwingCoach/ShotTracerViews.swift`.

Clips need 200 fps or more; slower ones get no line. How a line is made: the struck ball is the one there before impact and gone after. Its moving dot is picked out of the first 44 frames, because a ball flying away shrinks in a way leaves and birds don't, then followed up the sky for up to 0.85 s. A flight with drag and lift is fitted to those sightings and run on to the ground. No line is drawn when fewer than 0.08 s of flight was seen.

Turning it off: Settings > Labs > Shot tracer stops lines being made. The player's Layers sheet hides one while watching. It is on by default.

What it costs, on an iPhone 17 with an optimised build (24 December 2026): 2.0–2.6 s a swing on saved range clips, 1.3 s on two clips Auto had just saved, 3.3 s on an old Library swing with the networks still to load. Run beside coaching it would take coaching from 3.9 s to about 6.2 s a swing, so the two take turns (`ShotTracerStore.next`, `makeWay`): never while Auto records, never beside a coaching read, and new swings only once coaching is finished. The swing on screen goes between two coaching reads. A hot phone makes only that one, a critically hot phone none. Opening the review pauses Auto, so that is when a new swing gets its line. Older swings get theirs when opened, if they have positions and a slow-motion factor.

Checked on 307 range clips on a Mac (`detector_workbench/validation/shot_tracer/run.sh`): 269 get a line. On the 249 it shares with the detectSwings research version, the line passes the real ball at a median of 0.2 px (90th percentile 2 px). Weakest at dusk (34 of 48 clips). One line is known to be wrong: it follows the club. The dashed part has not been checked against a launch monitor.

## Known gaps and risks

- Detection needs range validation: irons, mats, grass, marker and downrange balls, glare, partial target occlusion, changed framing, and phone timing.
- Simulator runs check policy and control flow only. Uninterrupted music, Bluetooth routing, microphone audio, camera orientation in recorded files, detector timing and Photos deletion need a physical iPhone.
- Sessions group by when a swing entered the Library. A clip imported later groups by its import time, not its recording time.

## Invariants and their tests

- Portrait only: `SwingCoachTests/InterfaceOrientationPolicyTests/testBuiltAppIsPortraitOnly`, `SwingCoachUITests/CaptureControlsUITests/testPortraitPolicyAcrossTabsTrimAndReview`.
- Capture leaves the audio policy and microphone alone: `SwingCoachUITests/CaptureAudioUITests/testLaunchAndTabReentryLeaveAudioPolicyAndMicrophoneUntouched`.
- Playback mixes with other apps' audio: `SwingCoachTests/CaptureRecordingAudioSessionTests/testPlaybackPolicyMixesWithOtherAppsWithoutActivating`.
- Manual recording restores the previous audio setup: `SwingCoachTests/CaptureRecordingAudioSessionTests/testRecordingMixesAndRestoresPreviousPlaybackConfiguration`.
- Manual mode is hidden until turned on: `SwingCoachUITests/CaptureControlsUITests/testManualModeIsHiddenUntilTurnedOnInSettings`.
- Auto sessions continue within 30 idle minutes: `SwingCoachTests/AutoSessionContinuityTests`, `SwingCoachUITests/CaptureControlsUITests/testAutoSessionContinuesAfterLeavingCapture`.
- A new Auto session ignores the previous one's clips: `SwingCoachTests/AutoCaptureReviewSessionTests/testRestartIgnoresPreviousSessionRequestsAndCompletions`.
- Recordings an ended run left in tmp are cleared at the next launch, and nothing else is: `SwingCoachTests/LeftoverRecordingsTests`.
- Each source frame is encoded exactly once: `SwingCoachTests/SwingClipContextTests/testRollingWritersEncodeEachSourceFrameExactlyOnce`.
- Save to Photos off creates no Photos items; on creates one per save: `SwingCoachUITests/SavePhotosUITests`.
- A tile's picture is the exact poster frame, read from the clip once: `SwingCoachTests/LibraryAtScaleTests/testPosterIsTheExactFrameAndIsReadFromTheClipOnce`.
- The session header, its tiles and the review share one count, order and theme: `SwingCoachTests/CoachingSessionSummaryTests`.
- An unreadable library file is set aside, never saved over: `SwingCoachTests/LibraryAtScaleTests/testAnUnreadableLibraryIsSetAsideNotSavedOver`.
- App-only clips survive Photos validation: `SwingCoachTests/ClipStorageTests/testLocalClipSurvivesValidationSupportsPlaybackAndDeletesWithoutPhotos`.
- A failed Trim save leaves only the failed clips to retry: `SwingCoachUITests/TrimReviewUITests/testPartialSaveKeepsFailedClipReachableForRetry`.
- A flick moves exactly one swing: `SwingCoachUITests/FastSwipePagingUITests/testFastFlickMovesExactlyOneVideo`.
- Player controls stay outside the moving pages: `SwingCoachUITests/LibraryPagingUITests/testPlayerControlsStayOutsideMovingPages`.
- Swipes stay in the opened collection: `SwingCoachUITests/LibraryCollectionUITests`.
- Lock holds across paging: `SwingCoachUITests/ReviewLockUITests`.
- Drawn lines follow the saved swing from Auto review to Library: `SwingCoachUITests/AutoReviewAnnotationUITests/testLinesFollowSavedClipFromCaptureToLibraryAfterRelaunch`.
- A coaching drawing sits on its point of the video: `SwingCoachUITests/SwingCoachingUITests/testDrawingSitsOnTheVideo`.
- A swing that isn't judged says why and draws nothing: `SwingCoachUITests/SwingCoachingUITests/testSwingThatIsNotJudgedSaysWhyAndDrawsNothing`.
- Club checks aren't judged from a camera that is too high: `SwingCoachUITests/SwingCoachingUITests/testClubChecksAreNotJudgedFromACameraThatIsTooHigh`.- Tracers never run while Auto records, and wait for coaching: `SwingCoachTests/ShotTracerTests/testTracersWaitForAutoCoachingAndACoolPhone`.

## Untested invariants

- Armed Auto and an active Manual recording disable the idle timer, and the previous state is restored after.
- Auto asks for add-only Photos access when it arms.
- With Record sound off, Manual recording never touches the microphone or the audio session.
- Practice-swing capture and Record sound are off by default. Measure swings while Auto records is on.
- Every accepted swing needs repeated confident pose frames and repeated club detections.
- A stroke waiting on contact confirmation is never also saved as a practice swing.
- With limited Photos access, Library validation never removes a saved swing.
- Library-only deletion never removes a Photos asset.
- Reference swings never count toward captured-swing statistics or Photos validation.
- A finger lifting off a tile during or just after a pinch never opens or selects it.
- Starring a swing during review doesn't reorder the open collection.
- Drawn lines are never burned into exported videos.
- A line stroke that starts in the letterbox is ignored.
- A rotation mid-clip fails the export instead of saving a partly rotated video.
- No text is drawn, or shrinks to fit, below 11 points.
- Every control has at least a 44-point tap target.
- A level badge never shows a number.
- `Color.coachingLevel` marks coaching level and nothing else.
- Help text reaches 4.5:1 contrast on grouped backgrounds in light and dark.
- Finding titles are past tense.
