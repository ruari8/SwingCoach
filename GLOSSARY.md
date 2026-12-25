# SwingCoach glossary

Use these words in issues, tests, UI copy and docs. Code names are in backticks.

**Auto**: the capture mode that watches the camera and saves each detected swing by itself. _Avoid_: live mode, auto-record.

**Session** (`SwingSession`): swings grouped by time; a gap of 30 minutes or a new day starts a new one. _Avoid_: practice session, analysis run.

**Swing detection**: deciding that a swing with ball strike happened in continuous capture, and which window to keep as a clip. Not the P1–P10 positions. _Avoid_: event timing.

**Swing positions** (`SwingPositions`, P1–P10): the ten checkpoint frames of a down-the-line swing, found by `SwingPositionTCN`. _Avoid_: events, keyframes, phases.

**Capture frame rate**: frames recorded per second of real movement ("240 fps video"). _Avoid_: playback frame rate.

**Source video time**: time on the clip's playback timeline, including slow-motion stretch. Player timecodes and labels use it. _Avoid_: real time.

**Real swing time**: elapsed time of the actual movement. Tempo is reported in real time.

**Slow-motion factor** (`sourceTimeScale`): source video time divided by real swing time; 8 for 240 fps exported at 30 fps. Without it no real time is shown. _Avoid_: extra frames.

**Metric**: one named measurement at a swing position, with a zone, a level and a confidence (`CoachingMetricDefinition`). _Avoid_: score.

**Level**: how far a metric sits outside its zone, in steps; 0 is in zone. _Avoid_: grade.

**Drawing**: the line or shape on the video that shows the evidence behind a metric. _Avoid_: overlay, annotation (that word is for lines the golfer draws by hand).

**Pointer**: the one thing a swing's verdict tells the golfer to work on. _Avoid_: tip, finding, diagnosis.

**Session theme**: a fault that recurs across a session's judged swings. Co-occurring themes are not causes of each other. _Avoid_: root cause.

**Not judged**: measured but given no verdict (chip, moved camera, unclear positions, or club checks held for camera placement). _Avoid_: failed, error.

**Tempo**: backswing time (takeaway start to P4) over downswing time (P4 to P7), in real swing time.

**Drill** and **Feel** (planned, issue #89): a practice exercise, and a movement intention that does not claim to describe the body's literal motion.

**Shot tracer** (`ShotTracer`): the line drawn along the ball's flight, solid where the ball was seen and dashed where it was worked out. _Avoid_: ball tracking, trajectory.

**detectSwings**: the sibling repo where models are trained and validated before they ship here. Not the Swift method `detectSwings(in:)`.
