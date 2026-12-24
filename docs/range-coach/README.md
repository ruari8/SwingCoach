# Range coaching

## From the mat to the phone and back

| Where | What the golfer gets | Next action |
| --- | --- | --- |
| Tripod | Auto · Recap 5 · speaker off | Choose speech and cadence in one menu. Walk away. |
| At the mat | One brief spoken observation on the selected cadence | Keep hitting. Auto never opens a review for you. |
| Back at the phone | Compare → tap a picture → paused drawing | Explain the pictured check or choose another in All checks. |
| Explain | What the mark compares, where it landed, why it matters, Listen | A repeated pattern unlocks Practice. Guides and held checks stay neutral. |
| Practice | Pattern frequency, one feel, one rehearsal, optional At home | Try 3 swings returns to Auto. Club checks require a saved clip and stay in review. |
| Back at the mat | The same feel, count and Stop | A missed check shows why it didn't count. Review or dismiss when ready. |
| Review | Reps in zone, three pictures and their direction | Open a rep on the same check, repeat the set or finish. |

The theme comes from the existing session rules. Four swings and at least half of measurable swings must show the pattern. A grouped theme can include several observations, so practice tracks just the named drawing. A one-step miss says “Just outside” to avoid overinterpreting direction near a boundary. This is a display convention. We have no per-check estimate of measurement noise. Results describe three observations and make no claim about ball flight or lasting change.

A set belongs to the current Auto visit. Stop, backgrounding or leaving Auto retains a partial review in memory. First readings use body checks from frame copies. A later clip reading may revise a picture. Speech and practice measure swings while Auto records even when "Measure swings while Auto records" is off, because they have nothing to say otherwise; a hot phone still skips it. Speech is opt-in, uses the existing mixing audio session and follows the current route. During a set it replaces normal recaps. No recording of the golfer's voice is needed. Speaker, AirPods, music coexistence and capture performance still need physical range validation.

## Content

[Lesson rows](../../SwingCoach/RangeLessons.json) link each drawing to an existing [knowledge record](../coaching-knowledge/README.md). Measurement and zone language comes from the app's checks. The records give teaching context, not diagnostic matches. [Drills](../../SwingCoach/Models/RangeLesson.swift) adapt rehearsal and transfer ideas for the range and home. The general balanced-turn exercise borrows the rehearsal-to-target sequence from Ruffels C04–05. It does not prescribe a cause for a head movement. The adaptations have not been validated by a coach.

For the head-height check, compare the signed height change with the measured change in forward bend. The video can show a golfer standing taller. It cannot establish that the hips moved toward the ball, identify a miss or measure low point. [TPI describes the lower-body movement behind early extension](https://cdn.site.mytpi.com/improve-my-game/swing-characteristics/early-extension), and [Trackman explains how low point relates to strike](https://www.trackman.com/blog/trackman-talks-the-true-impact-factors). The iron exercise adapts the [PGA low-point drill](https://www.pga.com/story/pga-coach-shares-4-easy-golf-drills-to-improve-your-swing) with an imaginary line. Its three paths illustrate possible strikes, not measured trajectories.

**Compare with your in-zone swing** shows two frames at the same checkpoint, cropped together. It uses another judged swing from this session where that specific check was in range. It makes no claim that the example was a better shot or that the two swings used the same club.

## Optional development bridge for #101

1. Sign into Antigravity in T3 Code on the Mac. Run `python3 tools/range-bridge/bridge.py` from the checkout. Set `T3_BINARY` if the CLI is outside PATH and ~/.t3/bin.
2. In the Debug Simulator scheme add the launch argument `-range-neon`. No API key, paid API fallback, LAN listener or ATS exception is used. Subscription limits still apply.
3. Tap Explain on a judged check. The sheet opens immediately with local wording. If a generated version arrives later, tap Show AI wording to switch. Recording and browsing do not start T3 turns. Stop the bridge and relaunch the app to test offline behavior.

The Python adapter follows Pearathon's project registration and structured T3 CLI turn pattern. It registers a separate local workspace, selects `antigravity/gemini-4-neon?thought_level=low`, and accepts only lesson identifiers. Each uncached key starts a fresh T3 thread, whose agent is asked to settle it, so it leaves the T3 inbox when the turn succeeds. One generation runs at a time. A 90-ball visit with no taps generates zero turns. Repeated taps on one successful lesson reuse it. The 21 definitions include unjudged guides, which make no requests. Failures may be retried on another tap. Successful responses are cached per lesson until restart. A CLI timeout may leave a T3 turn running. Treat the local T3 account as trusted. No clip, name, measurement or user-supplied prompt is sent. Only a generic lesson fact and its key reach the model. Output shape and length are checked, factual accuracy is not guaranteed.

Swap `RangeExplaining` to change explanation and Listen script generation. AVSpeechSynthesizer reads the script. Auto uses short local verdicts so a delayed network response cannot interrupt a later swing. Release uses local content. Production model selection remains open.

## Reviewing the screens on real clips

This repository is public, so pictures of the golfer stay out of it: make them locally. The first 12 numbered clips from `scripts/media.py find 2026-11-15 --type auto-clips` go through the macOS coaching harness at 8×. Use `ui-council/tools/build_seed.py` with the original session, harness results and a scratch directory. Copy its Documents and Library into a disposable Simulator app container. Launch Debug with `-ui-testing-camera synthetic -ui-testing-auto-library -ui-testing-range-set`. The preview uses the first frame of the latest clip. The last three clips arrive during practice with their existing reports. This exercises UI and counting without live detection. Omit the last flag to review all twelve immediately. For the skipped-rep example only, the short clip was moved into the three held-out slots by swapping its fixture timestamp with clip 3. Its report and video are unchanged. Keep original footage and generated reports outside Git.

Run `scripts/verify.sh changed` and `python3 -B -m unittest discover -s tools/range-bridge`.
