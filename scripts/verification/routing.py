"""Which verify areas can observe a change. Used by `scripts/verify.sh changed`.

Rules are checked in order and every matching rule applies. A file no rule
matches is reported as unrouted: no committed check is known to reach it.
"""
import re
import subprocess
from pathlib import Path

ALL = ["smoke", "unit", "library", "review", "coaching", "capture", "trim", "storage"]

# (path regex, areas, note). Areas "lint" and "scripts" run on the Mac without a Simulator.
RULES = [
    (r"\.(md|html)$|^docs/|^GLOSSARY|^\.agents/|^\.claude/|^\.github/|^\.gitignore$", ["lint"], None),
    (r"^scripts/", ["scripts", "lint"], None),
    (r"^SwingCoach\.xcodeproj/|^TestPlans/|^SwingCoach/Info\.plist$|^SwingCoachUITests/Support/|"
     r"^SwingCoach/Models/(SwingLibrary|SwingLibraryFile|SwingClip|UITestFixture)\.swift$",
     ALL, "shared model or project settings: every default area reads it"),
    (r"^SwingCoach/(AppRootView|SwingCoachApp|Theme)\.swift$|^SwingCoach/Assets\.xcassets/", ["smoke"], None),
    (r"^SwingCoach/MLModels/", ["unit", "review", "coaching", "capture"],
     "model weights: real accuracy needs detector_workbench evaluators on footage; speed and heat need a phone"),
    (r"^SwingCoach/Theme\.swift$", ["library", "review", "coaching", "capture"], None),
    (r"^SwingCoach/Models/Coaching/|^SwingCoach/(SwingCoachingViews|AutoCoachingViews|CoachingPlayerViews|LibraryCoachingViews)\.swift$",
     ["coaching"], "real numbers need detector_workbench/validation/coaching/run.sh on clips; "
                   "the first reading during Auto needs a phone"),
    (r"^SwingCoach/Models/SwingPositions/", ["unit", "review", "coaching"],
     "live positions timing needs a phone"),
    (r"^SwingCoach/Models/ShotTracer/|^SwingCoach/ShotTracerViews\.swift$", ["unit", "review", "coaching"],
     "real lines need detector_workbench/validation/shot_tracer/run.sh on clips; time and heat need a phone"),
    (r"^detector_workbench/validation/shot_tracer/", [], "run detector_workbench/validation/shot_tracer/run.sh"),
    (r"^SwingCoach/LibraryView\.swift$", ["library"], "Photos import has no committed check: drive it"),
    (r"^SwingCoach/(SwingReviewPager|SwingDetailView|SwingVideoPlayer|PlaybackPositionControls|"
     r"ManualAnnotationCanvas|SwingLineAnnotations|PlaybackTransportGesture)\.swift$|"
     r"^SwingCoach/Models/(ManualAnnotationStore|VideoDisplayGeometry|SwingPoster)\.swift$", ["library", "review"], None),
    (r"^SwingCoach/(CaptureView|SettingsView|AutoSwingReviewView)\.swift$|"
     r"^SwingCoach/Models/(CaptureCadenceDiagnostics|PlaybackAudioSession|CameraLensData|CaptureRecordingAudioSession|"
     r"GolfObjectDetector|SwingDetectorV3AssetDetector|SwingDetectionTypes|SwingSession)\.swift$",
     ["capture"], "camera, fps, audio and detection timing need a phone"),
    (r"^SwingCoach/Models/(AutoRollingVideoBuffer|LeftoverRecordings|SwingClipContext|AutoSessionContinuity)\.swift$",
     ["capture", "trim"], "rolling-buffer timing needs a phone"),
    (r"^SwingCoach/(Models/Range(Lesson|Practice)\.swift|RangeLessonViews\.swift|RangeLessons\.json)$",
     ["unit", "coaching", "capture"], "verify speech routing and live cadence on a phone"),
    (r"^tools/range-bridge/", [], "python3 -B -m unittest discover -s tools/range-bridge"),
    (r"^SwingCoach/TrimView/|^SwingCoach/Models/(Trim\w+|VideoExporter|VideoTrimmer)\.swift$", ["trim"], None),
    (r"^SwingCoach/Models/ClipStorage", ["storage"], None),
    (r"^SwingCoach/Models/FootageCamera\.swift$", ["unit"], "on request: scripts/verify.sh footage"),
    (r"^SwingCoach/Models/SwingDetectorV3/|^SwingCoach/DebugReplayView\.swift$", ["unit"],
     "detector changes: python3 detector_workbench/validation/evaluate_swing_detector_v3.py --build"),
    (r"^SwingCoachTests/", ["unit"], None),
    (r"^detector_workbench/validation/coaching/", [], "run detector_workbench/validation/coaching/run.sh"),
]
FALLBACK = (r"^SwingCoach/.*\.swift$", ["smoke", "unit"],
            "no area is known to observe this file: write or run a focused XCUITest")


ON_REQUEST = {"UICouncilTourUITests": "run ui-council/capture.sh"}


def ui_test_areas(path, areas_by_test):
    """(areas, note) for a UI test file: the default areas that run its class, else a note saying how to run it."""
    match = re.match(r"^SwingCoachUITests/(\w+)\.swift$", path)
    if not match:
        return None
    name = match.group(1)
    areas = sorted(areas_by_test.get(name, set()))
    default = [a for a in areas if a in ALL]
    if default:
        return default, None
    if areas:
        return [], f"on request: scripts/verify.sh {' '.join(areas)}"
    return [], ON_REQUEST.get(name, "no verify area runs this class: add it to an area in scripts/verification/verify.py")


def route(paths, areas_by_test=None):
    """Returns (areas in ALL order plus host areas, notes, unrouted paths)."""
    areas_by_test = areas_by_test or {}
    chosen, notes, unrouted = set(), [], []
    for path in paths:
        hits = [(areas, note) for pattern, areas, note in RULES if re.search(pattern, path)]
        ui = ui_test_areas(path, areas_by_test)
        if ui is not None:
            hits.append(ui)
            if not ui[0]:
                unrouted.append(path)
        if not hits and re.search(FALLBACK[0], path):
            hits.append((FALLBACK[1], FALLBACK[2]))
            unrouted.append(path)
        elif not hits:
            unrouted.append(path)
        for areas, note in hits:
            chosen |= set(areas)
            if note and f"{path}: {note}" not in notes:
                notes.append(f"{path}: {note}")
    order = ALL + ["lint", "scripts"]
    return [a for a in order if a in chosen], notes, unrouted


def changed_paths(root, base="main"):
    """Committed changes since the merge base with `base`, plus uncommitted and untracked files."""
    def git(*args):
        return subprocess.run(["git", "-C", str(root), *args], capture_output=True, text=True).stdout
    merge_base = git("merge-base", base, "HEAD").strip() or "HEAD"
    # -z: git quotes names with accents or spaces otherwise, and no rule would match them.
    paths = git("diff", "-z", "--name-only", merge_base) + git("ls-files", "-z", "--others", "--exclude-standard")
    return sorted(set(paths.split("\0")) - {""})


def areas_by_test_class(areas):
    """Maps a test class name to the verify areas whose steps run it."""
    mapping = {}
    for area, steps in areas.items():
        for step in steps:
            for selector in step.tests:
                parts = selector.split("/")
                if len(parts) >= 2:
                    mapping.setdefault(parts[1], set()).add(area)
    return mapping
