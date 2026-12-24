# Local Media & Office Range Simulation

All private range footage and training media stay out of Git and live in one shared local directory outside the repository: `../SwingCoachMedia` (symlinked at `.media/` in the main checkout). Any worktree or agent can discover it automatically with `scripts/media.py`.

## Quick commands

- **See every session on this Mac:**
  ```bash
  python3 scripts/media.py list
  ```
- **Get the exact path to a session** (by date, id, `test15`, `latest-continuous`, or `latest-auto`; use `--type` when a date has both continuous and auto-clip sessions):
  ```bash
  python3 scripts/media.py find latest-continuous
  python3 scripts/media.py find 2026-11-15 --type auto-clips
  python3 scripts/media.py find test15
  ```
- **Ingest a new AirDropped range session from `~/Downloads`:**
  ```bash
  # Preview what would be ingested from the last 14 days of ~/Downloads
  python3 scripts/media.py ingest --from-downloads --dry-run

  # Ingest (uses zero-extra-space APFS clones by default; add --move to clear Downloads)
  python3 scripts/media.py ingest --from-downloads

  # Or point directly at an AirDropped folder or long .MOV file
  python3 scripts/media.py ingest ~/Downloads/my_range_folder
  ```
- **Audit exact duplicate video files (full SHA-256 verified, skipping symlinks/hard links) across `~/Downloads`, `.detectorTestV3/`, and `SwingCoachMedia/` (read-only):**
  ```bash
  python3 scripts/media.py duplicates
  ```
- **Refresh `index.json` after moving or adding files by hand:**
  ```bash
  python3 scripts/media.py rebuild-index
  ```

## Directory layout (`SwingCoachMedia/`)

| Path | Contents | Used for |
|---|---|---|
| `index.json` | Auto-generated catalog (dates, durations, time scales, clip counts, linked impact labels) | Fast lookup by agents and scripts (`scripts/media.py list`) |
| `sessions/continuous/` | Unbroken range recordings (mostly 240 fps slo-mo stored at 30 fps, `time_scale = 8`) named `YYYY-MM-DD_<label>.<ext>` | Real-time Auto simulation via `FootageCamera` on iPhone or Simulator, and detector evaluation |
| `sessions/auto-clips/` | One `YYYY-MM-DD/` folder per range trip containing individual Auto-saved clips (`swingcoach_*.mp4`), `capture-diagnostics.jsonl`, and `metadata.json` | Offline coaching checks, P1–P10 / annotation inspection, clip size & cadence analysis |
| `phone-fixtures/` | Small stream-copied continuous slices generated for quick phone simulation runs | Fast `devicectl` pushes to iPhone for office testing |
| `pr-evidence/<PR number>/` | Screenshots and recordings for a pull request that show a real golfer | Visual evidence for reviewers on this Mac |
| `coaching-knowledge/` | Symlink to local downloaded coaching reference videos (`.videos/coaching-knowledge/`) | Coaching knowledge extraction (`docs/coaching-knowledge/`) |
| `training-datasets/detectSwings` | Symlink to the sibling `detectSwings` ML workspace (IG pro swings, YouTube rounds, GolfDB) | Model training and dataset curation (app integration lives in `SwingCoach/`) |
| `training-datasets/mar-2026-clips` | Symlink to early March 2026 clips in `detector_model/video_data/` | Historical detector training labels |

### Pictures for a pull request

This repository is public, so a picture of a real golfer never goes in a commit, a PR description or a comment. Put it in `SwingCoachMedia/pr-evidence/<PR number>/` and name that folder in the description, so a reviewer on this Mac can open it. Where the point is the interface, take the screenshot from the drawn test golfer (`scripts/verify.sh` fixtures) instead: those can go on GitHub.

### Ground-truth labels (tracked in Git)

Labels stay in Git under `detector_workbench/validation/labels/` and are automatically linked into `index.json` by `scripts/media.py rebuild-index`:
- `detector_workbench/validation/labels/detector_test_v3_labels.json` (`test2`, `test4`, `test5`, `test7`, `test10`–`test15`)
- `detector_workbench/validation/labels/unseen_range_slow_only_labels.json` (`test16`–`test21`)

## Simulating the range on your iPhone from the office

1. Check the phone is connected and unlocked:
   ```bash
   scripts/phone.sh check
   ```
2. Push a continuous range session (or a quick 60 s real-time slice of one) to the app's `Documents/SimMedia/` folder and print the exact launch command:
   ```bash
   python3 scripts/media.py push-phone latest-continuous --slice 60
   ```
   Add `--use-labels` when testing a labelled session (`test15`, `test19`, etc.) to pass ground-truth `-footage-camera-impacts`, and `--launch` to start the app right away.
3. `FootageCamera` runs skip saving to Photos by default (`ClipStoragePreference.swift`), though on `main` clips still save into the app's local library. If your build includes `-sandbox-data` support, pass `--sandbox <name>` to `push-phone` to keep test swings in a throwaway sandbox folder. Pull diagnostics afterwards with `scripts/phone.sh pull <out-dir>`.

## Relationship between `SwingCoach` and `detectSwings`

- `detectSwings` (linked at `SwingCoachMedia/training-datasets/detectSwings`) is the offline ML dataset and model-training workspace (scraped pro IG swings, YouTube rounds, GolfDB, training scripts).
- `SwingCoach` is the iOS app, on-device CoreML models, detector validation (`detector_workbench/`), and coaching pipeline. Exported CoreML models cross over into `SwingCoach`; raw training video stays out of Git.
