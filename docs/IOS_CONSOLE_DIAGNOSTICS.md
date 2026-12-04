# iOS console diagnostics

Xcode shows messages from SwingCoach and from Apple frameworks running inside its process. A framework message labelled `Error` is not, by itself, proof that a recording, image or playback operation failed. Check the observable operation and the public API error together.

## Library playback messages

Apple's native video player analyses paused frames for text and objects by default; hiding controls or disabling touch does not stop it. SwingCoach owns its own controls and gestures, so `SwingVideoPlayer` turns that analysis off with [`allowsVideoFrameAnalysis`](https://developer.apple.com/documentation/avkit/avplayerviewcontroller/allowsvideoframeanalysis). The golf detector and coaching are unaffected.

On September 5, 2026, `LibraryPagingUITests.testPagingSettlesOnOneWholeVideo` on an iPhone 17 Simulator (iOS 26.3.1) reproduced the messages; paging passed throughout. Only `allowsVideoFrameAnalysis` changed between the last two runs.

| Message/event | Original SwiftUI player | Native controller, analysis enabled | Same controller, analysis disabled |
| --- | ---: | ---: | ---: |
| VisionKit processing requests | 40 | 40 | 0 |
| Cancelled MAD request errors | 11 | 8 | 0 |
| `Visual isTranslatable ... noObservations` | 29 | 32 | 0 |
| `verify_image_parameters: invalid image bits/pixel or bytes/row` | 21 | 25 | 0 |

Counts vary with cancellation timing; their absence with analysis off is the criterion. The cancellation messages describe abandoned analysis requests, not deleted or corrupted videos. The removal of the image-parameter error here does not prove every message with that text has the same cause. `includesStylesSubmenu` was not reproduced.

`scripts/verify.sh console` rejects these messages. It plays seeded synthetic clips, not the reference videos the counts came from, so a clean scan is weaker evidence for real footage, and it is Simulator proof only.

## Startup messages

| Message | Interpretation and action |
| --- | --- |
| `Reading from public effective user settings` | A settings-read diagnostic. The text does not report a failed operation. |
| Selected/configured `1920×1080 @ 240 fps` | SwingCoach's camera-format message. It describes configured settings, not measured delivered frame rate. |
| `FigXPCUtilities` / `FigCaptureSourceRemote`, `-17281` | Apple-internal capture diagnostics. Apple's developer support calls these likely benign when preview and sample-buffer delivery continue normally. A failed or frozen camera still needs investigation. |
| `FigAudioSession`, `-19224` | Apple-internal audio diagnostic. A fuller forum report names an unsupported internal operation, but the number alone does not prove microphone failure. Check thrown audio-session errors and actual recorded audio. |
| `numANECores: Unknown aneSubType` | Neural Engine identification diagnostic. It does not show whether Core ML inference succeeded or which compute device it used. |
| `FigApplicationStateMonitor`, `-19431` | Private application-state diagnostic; no verified public meaning or app-side failure. |
| `AppleProResHW_CheckPlatform ... IOServiceGetMatchingService failed` | A failed lookup in Apple's ProRes hardware component. It does not show that SwingCoach requested ProRes or that the video can't play. Verify the recording or playback result. |
| `Async` / `PlayerRemoteXPC`, `-12785` | Private media/player diagnostics with no verified public mapping. Check playback status instead of guessing from the number. |

The physical-iPhone startup logs have not been reproduced. The Simulator comparison removed the frame-analysis messages but other CoreMedia diagnostics remain, so the console is not "fixed" and the remaining messages are not known to be harmless.

For real capture failures, filter Xcode's console to subsystem `Pear.ai.SwingCoach`, category `Capture`. Audio-session errors and capture runtime errors are logged there with domain, code and description.

Sources: [Apple response on the capture diagnostics](https://developer.apple.com/forums/thread/810894), [reported audio diagnostic with its internal name](https://developer.apple.com/forums/tags/replaykit).
