#!/usr/bin/env python3
"""Run SwingCoach's verification areas on a disposable iOS Simulator.

Usage: scripts/verify.sh <area>... [--only TestClass[/testMethod]]... [--artifacts DIR]

Start here:
  changed  every area that can observe the files changed since main (committed,
           uncommitted and untracked), plus lint; docs-only changes run lint only.
           `--dry-run` prints the route without running it. An app area that
           already passed is skipped while nothing the app build or its tests
           read has changed since, in any worktree of this clone; `--fresh` or
           `--only` runs it anyway.

Default areas (`all` runs every one):
  smoke    launch, play a synthetic clip, go back, enter Capture
  unit     every SwingCoachTests unit test
  library  sessions, selection, export, deletion, filtered collections, paging and transport
  review   fast swipes, review Lock, annotations, review unit tests
  capture  capture controls and settings, audio policy, Manual -> Trim -> Cancel, Auto review annotations
  trim     Trim review and export, partial-save retry, extra footage and the Trim clock
  storage  Save to Photos OFF and ON, local clips, Photos rows

On the Mac, no Simulator:
  lint     scripts/lint_repo.py: links, doc paths, doc indexes, tracked ignored files
  scripts  Python unit tests under scripts/ (verification routing, knowledge library)

On request only:
  stress      fast swipes over 171 clips
  console     Library paging with a scan of the app's console for framework diagnostics
  trim-clock  slow-motion playback clock probe on macOS (no Simulator)
  footage     labelled range footage fed through Auto by the footage camera (needs the
              private .detectorTestV3/ videos; FOOTAGE_VIDEO picks one, default test15)

One build (build/verify/DerivedData, reused between runs) and one new Simulator serve
every area in a run; the Simulator is deleted on exit. The last line is PASS, FAIL or
BLOCKED <reason>, followed by the artifact directory.
"""
import argparse
import fcntl
import json
import os
import plistlib
import re
import shutil
import signal
import sqlite3
import subprocess
import sys
import time
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Callable, Optional

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(Path(__file__).resolve().parent))
import passes  # noqa: E402
import routing  # noqa: E402
BUNDLE = "Pear.ai.SwingCoach"
DEVICE_TYPE = "com.apple.CoreSimulator.SimDeviceType.iPhone-17"
DERIVED_DATA = ROOT / "build/verify/DerivedData"
UI = "SwingCoachUITests"
UNIT = "SwingCoachTests"
FIXTURE_RECORDINGS = "ui-fixture-recording-*.mp4"


class Blocked(Exception):
    pass


class Failed(Exception):
    pass


@dataclass
class Step:
    name: str
    tests: list
    plan: str = "SwingCoach"
    before: Optional[Callable] = None
    after: Optional[Callable] = None
    # The after-check applies only when this selector ran in full.
    check_on: Optional[str] = None


@dataclass
class Run:
    artifacts: Path
    device: str = ""
    log: list = field(default_factory=list)
    state: dict = field(default_factory=dict)

    def container(self):
        return Path(sh("xcrun", "simctl", "get_app_container", self.device, BUNDLE, "data"))


def sh(*command, check=True, log=None, timeout=None, env=None):
    """Run a command; return stdout, or write stdout and stderr to `log`."""
    if log:
        with open(log, "a") as out:
            result = subprocess.run(command, stdout=out, stderr=subprocess.STDOUT, timeout=timeout, env=env)
        output = ""
    else:
        result = subprocess.run(command, capture_output=True, text=True, timeout=timeout, env=env)
        output = result.stdout.strip()
    if check and result.returncode:
        detail = f" (see {log})" if log else f": {result.stderr.strip()[-800:]}"
        raise Failed(f"`{' '.join(map(str, command[:4]))} …` exited {result.returncode}{detail}")
    return output if not log else result.returncode


def privacy(run, action, *services):
    for service in services:
        sh("xcrun", "simctl", "privacy", run.device, action, service, BUNDLE)


# MARK: - External checks: app files, settings and the Simulator's Photos rows


def clear_fixture_recordings(run):
    for leftover in (run.container() / "tmp").glob(FIXTURE_RECORDINGS):
        leftover.unlink()


def assert_no_fixture_recordings(run):
    leftovers = sorted(p.name for p in (run.container() / "tmp").glob(FIXTURE_RECORDINGS))
    assert not leftovers, f"Recordings were not removed after Trim: {leftovers}"
    return "no temporary recordings left in tmp"


def library(run):
    root = run.container()
    swings = json.loads((root / "Documents/swing_library.json").read_text())
    return root, swings, root / "Library/Application Support/SwingVideos"


def check_deletion(run):
    _, swings, videos = library(run)
    assert len(swings) == 3 and all(s["isReference"] for s in swings), swings
    files = {p.name for p in videos.iterdir()}
    assert files == {s["localVideoFilename"] for s in swings}, files
    return "only the 3 references remain on disk, with exactly their video files"


def preferences(run):
    path = run.container() / f"Library/Preferences/{BUNDLE}.plist"
    return plistlib.loads(path.read_bytes()) if path.exists() else {}


def trim_check(variant):
    """Saved clips have video and audio at the expected length."""
    def check(run):
        root, swings, videos = library(run)
        prefs = preferences(run)
        personal = [s for s in swings if not s.get("isReference")]
        expected_clips, expected_seconds = {"export": (3, 3.0), "partial": (3, 3.0), "context": (3, 30.0)}[variant]
        assert len(personal) == expected_clips, personal
        if variant == "context":
            assert prefs["capture.extraSecondsBeforeSwing"] == 0.5, prefs
            assert prefs["capture.extraSecondsAfterSwing"] == 2.25, prefs
        for swing in personal:
            video = videos / swing["localVideoFilename"]
            assert video.is_file(), video
            probe = json.loads(sh("ffprobe", "-v", "error", "-show_streams", "-show_format", "-of", "json", str(video)))
            assert {stream["codec_type"] for stream in probe["streams"]} == {"video", "audio"}, probe
            assert abs(float(probe["format"]["duration"]) - expected_seconds) < 0.15, probe
            # Fixture audio is silent; the Simulator plays it through the Mac's speakers.
            levels = subprocess.run(["ffmpeg", "-v", "info", "-i", str(video), "-af", "volumedetect", "-f", "null", "-"],
                                    capture_output=True, text=True).stderr
            peak = next(line.split("max_volume:")[1].split()[0] for line in levels.splitlines() if "max_volume:" in line)
            assert peak == "-inf" or float(peak) <= -60, f"{video.name} audio peaks at {peak} dB"
        assert_no_fixture_recordings(run)
        return f"{len(personal)} saved clips with silent audio and video, {expected_seconds:g} s each"
    return check


def photos_db(run):
    return Path.home() / f"Library/Developer/CoreSimulator/Devices/{run.device}/data/Media/PhotoData/Photos.sqlite"


def photos_assets(run):
    path = photos_db(run)
    if not path.exists():
        return set()
    with sqlite3.connect(f"file:{path}?mode=ro", uri=True) as db:
        return {row[0].upper() for row in db.execute("SELECT ZUUID FROM ZASSET WHERE ZTRASHEDSTATE = 0")}


def grant_photos(run):
    privacy(run, "grant", "photos", "photos-add")


def storage_before(phase):
    def before(run):
        if "photos_baseline" not in run.state:
            run.state["photos_baseline"] = photos_assets(run)
            (run.artifacts / "photos-baseline.json").write_text(json.dumps(sorted(run.state["photos_baseline"])))
        privacy(run, "grant" if phase == "on" else "revoke", "photos", "photos-add")
    return before


def storage_check(phase):
    """OFF keeps every clip local with Photos denied. ON keeps the two clips saved
    locally before switching ON, and adds exactly one Photos asset per new clip."""
    def check(run):
        root, swings, videos = library(run)
        tcc = Path.home() / f"Library/Developer/CoreSimulator/Devices/{run.device}/data/Library/TCC/TCC.db"
        with sqlite3.connect(f"file:{tcc}?mode=ro", uri=True) as db:
            authorization = dict(db.execute("SELECT service, auth_value FROM access WHERE client = ?", (BUNDLE,)))
        assert authorization.get("kTCCServicePhotosAdd") == (2 if phase == "on" else 0), authorization
        personal = [s for s in swings if not s.get("isReference")]
        local = [s for s in personal if not s["photoAssetID"]]
        in_photos = [s for s in personal if s["photoAssetID"]]
        # OFF: Manual full and ranged clips stay; the Auto clip is deleted in the test.
        # ON: the same two clips, saved before switching ON, stay local.
        assert len(local) == 2, personal
        assert len(in_photos) == (3 if phase == "on" else 0), personal
        for swing in personal:
            clip = videos / swing["localVideoFilename"]
            assert clip.is_file() and clip.stat().st_size > 0, clip
        before, after = run.state["photos_baseline"], photos_assets(run)
        assert before <= after, "Verification removed a pre-existing Photos asset"
        created = after - before
        expected = {s["photoAssetID"].split("/")[0].upper() for s in in_photos}
        assert created == expected, {"unexpected": sorted(created - expected), "missing": sorted(expected - created)}
        return f"{len(local)} local-only and {len(in_photos)} Photos-backed clips; {len(created)} new Photos assets"
    return check


# MARK: - Console scan (on request)

CONSOLE_MARKERS = ["VKCImageAnalyzerRequest", "Error processing request from MAD",
                   "Visual isTranslatable", "verify_image_parameters: invalid image"]


def console_before(run):
    predicate = ('process == "SwingCoach" AND (subsystem == "com.apple.VisionKit" OR subsystem == "com.apple.Translation"'
                 ' OR subsystem == "com.apple.coregraphics" OR subsystem == "Pear.ai.SwingCoach")')
    log = open(run.artifacts / "console.log", "w")
    run.state["console"] = subprocess.Popen(
        ["xcrun", "simctl", "spawn", run.device, "log", "stream", "--level", "debug", "--style", "compact",
         "--predicate", predicate], stdout=log, stderr=subprocess.STDOUT)


def console_check(run):
    stream = run.state.pop("console")
    assert stream.poll() is None, "The console stream died; diagnostics were not observed"
    stream.terminate()
    stream.wait()
    text = (run.artifacts / "console.log").read_text(errors="replace")
    assert "SwingCoach[" in text, "No app console events captured"
    counts = {marker: text.count(marker) for marker in CONSOLE_MARKERS}
    (run.artifacts / "console-summary.json").write_text(json.dumps(counts, indent=2) + "\n")
    assert not any(counts.values()), counts
    warnings = [line for line in (run.artifacts / "build.log").read_text(errors="replace").splitlines()
                if "warning:" in line and "TrimView.swift:" in line]
    assert not warnings, warnings
    return "no frame-analysis diagnostics in the console; no TrimView compiler warnings"


# MARK: - Footage camera (on request, private range footage)

FOOTAGE_LABELS = ROOT / "detector_workbench/validation/labels/detector_test_v3_labels.json"


def footage_source(video_id):
    videos = {v["id"]: v for v in json.loads(FOOTAGE_LABELS.read_text())["videos"]}
    if video_id not in videos:
        raise Blocked(f"no footage labels for {video_id} in {FOOTAGE_LABELS.relative_to(ROOT)}")
    video = videos[video_id]
    main_checkout = Path(sh("git", "-C", str(ROOT), "rev-parse", "--path-format=absolute", "--git-common-dir")).parent
    for folder in (ROOT, main_checkout):
        path = folder / ".detectorTestV3" / video["filename"]
        if path.is_file():
            return video, path
    for media_root in (ROOT / ".media", main_checkout / ".media", main_checkout.parent / "SwingCoachMedia"):
        cont = media_root / "sessions" / "continuous"
        if cont.is_dir():
            for match in sorted(cont.iterdir()):
                if not match.is_file():
                    continue
                m = re.search(r"(?:v3-|unseen-|^)(test)(\d+)", match.stem, re.IGNORECASE)
                if m and f"test{int(m.group(2))}" == video_id.lower():
                    return video, match
                if match.name == video["filename"]:
                    return video, match
    raise Blocked(f"footage needs {video['filename']} in .detectorTestV3/ or SwingCoachMedia/sessions/continuous/")


def footage_before(run):
    video, path = footage_source(os.environ.get("FOOTAGE_VIDEO", "test15"))
    scale = video["source_time_scale"]
    # Labels are source-timeline seconds; a bucket label covers [start, end].
    impacts = [(label["start"] + label["end"]) / 2 / scale for label in video["impact_time_labels"]]
    duration = float(sh("ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(path)))
    documents = run.container() / "Documents"
    documents.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(path, documents / video["filename"])
    run.state["footage_expected"] = video["expected_swing_count"]
    run.state["test_env"] = {
        "TEST_RUNNER_FOOTAGE_FILE": video["filename"], "TEST_RUNNER_FOOTAGE_TIME_SCALE": f"{scale:g}",
        "TEST_RUNNER_FOOTAGE_IMPACTS": ",".join(f"{t:.4f}" for t in impacts),
        "TEST_RUNNER_FOOTAGE_EXPECTED": str(video["expected_swing_count"]),
        "TEST_RUNNER_FOOTAGE_SECONDS": str(int(duration / scale) + 1),
    }
    privacy(run, "grant", "photos", "photos-add")


def footage_check(run):
    """Every labelled impact is fed and saved, the end of the footage flushes the last
    clip when it must, and once Auto stops the kept recordings cover the footage."""
    run.state.pop("test_env", None)
    expected = run.state["footage_expected"]
    root = run.container()
    shutil.copy(root / "Library/Application Support/CaptureDiagnostics/capture.jsonl", run.artifacts / "capture.jsonl")
    events = [json.loads(line) for line in (run.artifacts / "capture.jsonl").read_text().splitlines()]
    run_id = [e for e in events if e["boundary"] == "footage-start"][-1]["runID"]
    events = [e for e in events if e["runID"] == run_id]

    def find(boundary):
        return [e for e in events if e["boundary"] == boundary]

    end = find("footage-end")
    assert end, "footage-end missing: the footage did not finish"
    feed = end[-1]["values"]
    impacts, saved = find("footage-impact"), find("swing-saved")
    assert len(impacts) == expected, f"{len(impacts)} labelled impacts fed, expected {expected}"
    assert len(saved) == expected, f"{len(saved)} swings saved, expected {expected}"
    for boundary in ("camera", "detector", "writer-start", "export-written"):
        assert find(boundary), f"no {boundary} events in the diagnostics log"
    # Each save follows its labelled impact: impact -> export-start (detection id) -> swing-saved (chunk id).
    starts = {e["state"]["detection"]: e for e in find("export-start")}
    saved_by_chunk = {e["id"]: e for e in saved}
    latencies = [round(saved_by_chunk[starts[i["id"]]["id"]]["uptime"] - i["uptime"], 2) for i in impacts]
    # A swing within its clip's 0.8 s tail of the end completes only through the
    # end-of-footage flush. Other videos end later and never need it.
    needs_flush = max(e["values"]["footageTime"] for e in impacts) > feed["footageSeconds"] - 0.8
    if needs_flush:
        assert max(e["uptime"] for e in saved) > end[-1]["uptime"], "no clip was saved by the end-of-footage flush"

    kept = sorted((root / "Documents/KeptRecordings").rglob("*.mov"))
    assert kept, "Keep Auto recordings kept no files"
    assert not find("keep-recordings-failed"), find("keep-recordings-failed")
    assert len(find("recording-kept")) == len(kept), (len(find("recording-kept")), len(kept))
    kept_seconds = sum(float(sh("ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0",
                                str(f))) for f in kept)
    assert kept_seconds >= 0.9 * feed["footageSeconds"], \
        f"kept recordings cover {kept_seconds:.1f} s of {feed['footageSeconds']:.1f} s of footage"

    # Every swing the detector kept or rejected is logged with its reason.
    # The Simulator has no Vision pose, so it may reject every swing (no_human);
    # the verdicts must still be there.
    verdicts = find("detector-candidate")
    accepted = [e for e in verdicts if e["state"]["accepted"] == "yes"]
    assert verdicts, "no detector-candidate events in the diagnostics log"
    # Candidate ids count up from 1 per detector, so a dropped verdict leaves a gap.
    previous = 0
    for e in verdicts:
        current = int(e["id"])
        assert current in (previous + 1, 1), f"detector-candidate {previous + 1} missing before {current}"
        previous = current
    assert len(accepted) >= len(find("detector-swing")), \
        f"{len(accepted)} accepted candidates logged for {len(find('detector-swing'))} detected swings"
    assert all("ballLock" in e["state"] for e in find("detector")), "detector events lack ballLock"
    failures = {}
    for e in verdicts:
        failures[e["state"]["failure"]] = failures.get(e["state"]["failure"], 0) + 1

    label_times = [e["values"]["impactTime"] for e in impacts]
    candidates = [e["values"]["relativeTime"] for e in find("detector-state") if e["state"]["state"] == "impactCandidate"]
    dropped = {}
    for e in find("camera"):
        for key, value in e["values"].items():
            if key.startswith("dropped_"):
                dropped[key[8:]] = dropped.get(key[8:], 0) + value
    mean_ms = [e["values"].get("meanInferenceMS", 0) for e in find("detector") if e["values"].get("inferences")]
    total = feed["delivered"] + feed["droppedOutOfBuffers"] + feed["droppedLate"]
    metrics = {
        "footageSeconds": round(feed["footageSeconds"], 1), "framesDelivered": int(feed["delivered"]),
        "framesDroppedOutOfBuffers": int(feed["droppedOutOfBuffers"]), "framesDroppedLate": int(feed["droppedLate"]),
        "deliveredShare": round(feed["delivered"] / total, 3) if total else 0, "cameraDropSummary": dropped,
        "swingsExpected": expected, "swingsSaved": len(saved),
        "detectorImpactCandidates": len(candidates),
        "labelsWithDetectorCandidateWithin1s": sum(any(abs(c - t) <= 1.0 for c in candidates) for t in label_times),
        "detectorSwingsAccepted": len(find("detector-swing")), "impactToSavedSeconds": latencies,
        "detectorCandidatesByFailure": failures,
        "labelsWithLoggedCandidateWithin1s": sum(any(abs(e["values"].get("impactTime", -9) - t) <= 1.0 for e in verdicts)
                                                 for t in [i["values"]["impactTime"] for i in impacts]),
        "detectorMeanInferenceMS": round(sum(mean_ms) / len(mean_ms), 1) if mean_ms else None,
        "keptRecordings": len(kept), "keptSeconds": round(kept_seconds, 1),
        "swingPositions": {"stored": len(find("swing-positions")), "failed": len(find("swing-positions-failed"))},
    }
    (run.artifacts / "footage-metrics.json").write_text(json.dumps(metrics, indent=2))
    return (f"{len(saved)}/{expected} labelled swings fed and saved, impact to save {latencies} s, "
            f"end-of-footage flush {'needed and saved' if needs_flush else 'not needed'}; "
            f"{len(kept)} kept recordings cover {kept_seconds:.0f} of {feed['footageSeconds']:.0f} s")


# MARK: - Areas

AREAS = {
    "smoke": [Step("smoke", [f"{UI}/SmokeUITests"])],
    "unit": [Step("unit", [UNIT], plan="Unit")],
    "library": [
        Step("library", [f"{UI}/LibrarySessionsUITests", f"{UI}/LibraryCollectionUITests",
                         f"{UI}/LibraryPagingUITests", f"{UNIT}/SwingSessionTests"],
             before=lambda run: privacy(run, "grant", "photos")),
        Step("library-deletion", [f"{UI}/LibraryDeletionUITests"],
             after=check_deletion, check_on=f"{UI}/LibraryDeletionUITests"),
    ],
    "review": [Step("review", [f"{UI}/FastSwipePagingUITests", f"{UI}/ReviewLockUITests",
                               f"{UI}/ReviewAnnotationUITests", f"{UI}/PlayerPositionsUITests",
                               f"{UNIT}/SwingReviewTests", f"{UNIT}/PositionScrubMappingTests"])],
    "coaching": [Step("coaching", [f"{UI}/SwingCoachingUITests", f"{UNIT}/SwingCoachingTests",
                                   f"{UNIT}/CoachingWalkthroughTests"])],
    "capture": [Step("capture", [f"{UI}/CaptureControlsUITests", f"{UI}/CaptureAudioUITests",
                                 f"{UI}/ManualTrimCancelUITests", f"{UI}/AutoReviewAnnotationUITests",
                                 f"{UNIT}/CaptureRecordingAudioSessionTests", f"{UNIT}/CaptureDiagnosticsExportTests",
                                 f"{UNIT}/InterfaceOrientationPolicyTests"],
                     before=grant_photos, after=assert_no_fixture_recordings, check_on=f"{UI}/ManualTrimCancelUITests")],
    "trim": [
        Step("trim-export", [f"{UI}/TrimReviewUITests/testManualTrimSelectionReviewAndExport",
                             f"{UNIT}/TrimClipPreparationTests"],
             before=grant_photos, after=trim_check("export"),
             check_on=f"{UI}/TrimReviewUITests/testManualTrimSelectionReviewAndExport"),
        Step("trim-partial-save", [f"{UI}/TrimReviewUITests/testPartialSaveKeepsFailedClipReachableForRetry"],
             before=grant_photos, after=trim_check("partial"),
             check_on=f"{UI}/TrimReviewUITests/testPartialSaveKeepsFailedClipReachableForRetry"),
        Step("trim-context", [f"{UI}/TrimReviewUITests/testContextSettingsPersistAndTrimClockMatchesPlayback",
                              f"{UNIT}/SwingClipContextTests", f"{UNIT}/AutoCaptureReviewSessionTests"],
             before=grant_photos, after=trim_check("context"),
             check_on=f"{UI}/TrimReviewUITests/testContextSettingsPersistAndTrimClockMatchesPlayback"),
    ],
    "storage": [
        Step("storage-off", [f"{UI}/SavePhotosUITests/testOffPersistsAndSavesManualTrimAndAutoLocally",
                             f"{UNIT}/ClipStorageTests"],
             before=storage_before("off"), after=storage_check("off"),
             check_on=f"{UI}/SavePhotosUITests/testOffPersistsAndSavesManualTrimAndAutoLocally"),
        Step("storage-on", [f"{UI}/SavePhotosUITests/testOnCreatesPhotosCopiesForManualTrimAndAuto"],
             before=storage_before("on"), after=storage_check("on"),
             check_on=f"{UI}/SavePhotosUITests/testOnCreatesPhotosCopiesForManualTrimAndAuto"),
    ],
    "stress": [Step("stress", [f"{UI}/FastSwipeStressUITests"], plan="OnRequest")],
    "console": [Step("console", [f"{UI}/LibraryPagingUITests"], before=console_before, after=console_check,
                     check_on=f"{UI}/LibraryPagingUITests")],
    "footage": [Step("footage", [f"{UI}/FootageCameraUITests", f"{UNIT}/FootageCameraTests"], plan="OnRequest",
                     before=footage_before, after=footage_check, check_on=f"{UI}/FootageCameraUITests")],
}
DEFAULT_AREAS = ["smoke", "unit", "library", "review", "coaching", "capture", "trim", "storage"]
MAC_ONLY_AREAS = {"trim-clock", "lint", "scripts"}


def within(selector, scope):
    return selector == scope or selector.startswith(scope + "/")


def only_selector(only):
    target = UI if only.split("/")[0].endswith("UITests") else UNIT
    return f"{target}/{only}"


def narrowed(step, only):
    """The step's selectors intersected with the --only selectors, or None when they do not overlap."""
    if not only:
        return step.tests
    tests = []
    for selector in step.tests:
        for wanted in only:
            if within(selector, wanted):
                tests.append(selector)
            elif within(wanted, selector):
                tests.append(wanted)
    return list(dict.fromkeys(tests)) or None


# MARK: - Running


def executed_tests(result):
    tree = json.loads(sh("xcrun", "xcresulttool", "get", "test-results", "tests", "--path", str(result)))
    cases = []

    def walk(node, bundle=None, suite=None):
        kind = node.get("nodeType")
        if kind in ("Unit test bundle", "UI test bundle"):
            bundle = node["name"]
        elif kind == "Test Suite":
            suite = node["name"]
        elif kind == "Test Case":
            cases.append((f"{bundle}/{suite}/{node['name'].removesuffix('()')}", node.get("result")))
        for child in node.get("children", []):
            walk(child, bundle, suite)

    for node in tree["testNodes"]:
        walk(node)
    return cases


def run_step(run, step, tests):
    started = time.monotonic()
    result = run.artifacts / f"{step.name}.xcresult"
    if step.before:
        step.before(run)
    clear_fixture_recordings(run)
    log = run.artifacts / f"{step.name}.log"
    status = sh("xcodebuild", "-project", str(ROOT / "SwingCoach.xcodeproj"), "-scheme", "SwingCoach",
                "-testPlan", step.plan, "-destination", f"platform=iOS Simulator,id={run.device}",
                "-derivedDataPath", str(DERIVED_DATA), "-parallel-testing-enabled", "NO",
                "-resultBundlePath", str(result), *[f"-only-testing:{t}" for t in tests],
                "CODE_SIGNING_ALLOWED=NO", "test-without-building", check=False, log=log,
                env={**os.environ, **run.state.get("test_env", {})})
    entry = {"step": step.name, "tests": tests}
    if not result.exists():
        raise Failed(f"{step.name}: xcodebuild exited {status} without a result bundle; see {log}")
    summary = json.loads(sh("xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(result)))
    (run.artifacts / f"{step.name}-summary.json").write_text(json.dumps(summary, indent=2))
    sh("xcrun", "xcresulttool", "export", "attachments", "--path", str(result),
       "--output-path", str(run.artifacts / "screenshots" / step.name), check=False)
    entry.update(passed=summary["passedTests"], failed=summary["failedTests"], skipped=summary["skippedTests"])
    run.log.append(entry)
    problems = [f"{f['testIdentifierString']}: {f['failureText']}" for f in summary.get("testFailures", [])]
    if summary["skippedTests"]:
        problems.append(f"{summary['skippedTests']} skipped; every selected test must run")
    cases = executed_tests(result)
    for selector in tests:
        if not any(within(name, selector) for name, _ in cases):
            problems.append(f"{selector} matched no test")
    if problems or status or summary["failedTests"] or summary["passedTests"] != summary["totalTestCount"]:
        problems.append(f"xcodebuild exited {status}; see {log}")
        entry["seconds"] = round(time.monotonic() - started)
        raise Failed(f"{step.name}: " + "; ".join(problems))
    if step.after and any(within(t, step.check_on) for t in tests):
        try:
            entry["check"] = step.after(run)
        except AssertionError as error:
            entry["seconds"] = round(time.monotonic() - started)
            raise Failed(f"{step.name} external check: {error}")
    entry["seconds"] = round(time.monotonic() - started)


def run_trim_clock(run):
    """The legacy observer interval must reproduce the old jumps; the production one must not."""
    started = time.monotonic()
    scratch = run.artifacts / "trim-clock"
    scratch.mkdir()
    sh("ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=black:size=64x64:rate=240:duration=4",
       "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", str(scratch / "clock.mp4"))
    sh("swiftc", str(ROOT / "SwingCoach/Models/TrimTimecode.swift"),
       str(ROOT / "scripts/verification/TrimPlaybackClockProbe.swift"), "-o", str(scratch / "probe"))
    legacy = subprocess.run([str(scratch / "probe"), str(scratch / "clock.mp4"), "--legacy-interval"],
                            capture_output=True, text=True)
    (scratch / "before.txt").write_text(legacy.stdout)
    if legacy.returncode == 0:
        raise Failed("trim-clock: the legacy interval did not reproduce the timer jumps")
    current = sh(str(scratch / "probe"), str(scratch / "clock.mp4"))
    (scratch / "after.txt").write_text(current)
    run.log.append({"step": "trim-clock", "tests": ["TrimPlaybackClockProbe"], "passed": 1, "failed": 0,
                    "skipped": 0, "seconds": round(time.monotonic() - started),
                    "check": "slow-motion playback clock advances in tenths"})


def run_host_check(run, name, command):
    started = time.monotonic()
    log = run.artifacts / f"{name}.log"
    status = sh(*command, check=False, log=log)
    run.log.append({"step": name, "seconds": round(time.monotonic() - started),
                    "check": f"{' '.join(command[-2:])} exited {status}"})
    if status:
        raise Failed(f"{name} failed; see {log}")


def link_worktree_assets():
    """A git worktree lacks the main checkout's ignored assets; link the ones checks use.
    The links match .gitignore, so they can never be committed."""
    main_checkout = Path(sh("git", "-C", str(ROOT), "rev-parse", "--path-format=absolute",
                            "--git-common-dir")).parent
    if main_checkout == ROOT:
        return
    links = [(main_checkout / "tools/venv", ROOT / "tools/venv")]
    links += [(video, ROOT / "SwingCoach/ReferenceSwings" / video.name)
              for video in (main_checkout / "SwingCoach/ReferenceSwings").glob("*.mp4")]
    for source, target in links:
        if source.exists() and not target.exists() and not target.is_symlink():
            target.parent.mkdir(parents=True, exist_ok=True)
            target.symlink_to(source)


def toolchain():
    """The Xcode and Simulator versions the areas run on."""
    if not shutil.which("xcodebuild"):
        return ""
    return sh("xcodebuild", "-version", check=False) + sh("xcrun", "simctl", "list", "runtimes", check=False)


def preflight(areas):
    needs = {"xcodebuild": True, "ffprobe": bool({"trim", "footage"} & set(areas)),
             "ffmpeg": bool({"trim", "trim-clock"} & set(areas))}
    for tool, needed in needs.items():
        if needed and not shutil.which(tool):
            raise Blocked(f"{tool} is not installed")
    if "footage" in areas:
        footage_source(os.environ.get("FOOTAGE_VIDEO", "test15"))


def create_simulator(run):
    name = f"SwingCoach Verify {run.artifacts.name}"
    try:
        run.device = sh("xcrun", "simctl", "create", name, DEVICE_TYPE)
    except Failed as error:
        raise Blocked(f"cannot create an iPhone 17 Simulator: {error}")
    sh("xcrun", "simctl", "boot", run.device)
    sh("xcrun", "simctl", "bootstatus", run.device, "-b", timeout=600)


def delete_simulator(run):
    if not run.device:
        return "no Simulator created"
    sh("xcrun", "simctl", "shutdown", run.device, check=False)
    sh("xcrun", "simctl", "delete", run.device, check=False)
    devices = json.loads(sh("xcrun", "simctl", "list", "devices", "--json"))["devices"]
    if any(d["udid"] == run.device for group in devices.values() for d in group):
        return f"Simulator {run.device} still exists"
    return f"Simulator {run.device} deleted"


def build(run):
    started = time.monotonic()
    status = sh("xcodebuild", "-project", str(ROOT / "SwingCoach.xcodeproj"), "-scheme", "SwingCoach",
                "-configuration", "Debug", "-destination", f"platform=iOS Simulator,id={run.device}",
                "-derivedDataPath", str(DERIVED_DATA), "CODE_SIGNING_ALLOWED=NO", "build-for-testing",
                check=False, log=run.artifacts / "build.log")
    run.state["build_seconds"] = round(time.monotonic() - started)
    if status:
        raise Failed(f"build failed; see {run.artifacts / 'build.log'}")
    sh("xcrun", "simctl", "install", run.device,
       str(DERIVED_DATA / "Build/Products/Debug-iphonesimulator/SwingCoach.app"))


def report(run, areas, verdict, skipped):
    lines = [f"{'step':<20}{'pass':>6}{'fail':>6}{'skip':>6}{'sec':>6}  check"]
    for entry in run.log:
        lines.append(f"{entry['step']:<20}{entry.get('passed', '-'):>6}{entry.get('failed', '-'):>6}"
                     f"{entry.get('skipped', '-'):>6}{entry.get('seconds', '-'):>6}  {entry.get('check', '')}")
    for area, entry in skipped.items():
        lines.append(f"{area:<20}already passed at {entry['at']} on the same app and tests: {entry['artifacts']}")
    if "build_seconds" in run.state:
        lines.append(f"build: {run.state['build_seconds']} s")
    (run.artifacts / "report.json").write_text(json.dumps(
        {"areas": areas, "verdict": verdict, "already_passed": skipped, "steps": run.log, **{k: v for k, v in run.state.items()
                                                                     if k == "build_seconds"}}, indent=2))
    print("\n".join(lines))


SIMULATOR_LOCK = Path.home() / "Library/Caches/SwingCoach/verify-simulator.lock"


def take_simulator_turn():
    """One Simulator run at a time on this Mac, across checkouts and worktrees (Ruari hears and feels them).
    Held until this process exits."""
    SIMULATOR_LOCK.parent.mkdir(parents=True, exist_ok=True)
    handle = open(SIMULATOR_LOCK, "w")
    try:
        fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        print("waiting: another checkout's verify run has the Simulator", flush=True)
        fcntl.flock(handle, fcntl.LOCK_EX)
    take_simulator_turn.handle = handle


def main():
    parser = argparse.ArgumentParser(prog="scripts/verify.sh", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("areas", nargs="+", metavar="area")
    parser.add_argument("--only", action="append", help="run only TestClass or TestClass/testMethod within the areas; repeatable")
    parser.add_argument("--artifacts", type=Path, help="artifact directory (default .verification-artifacts/verify/<time>)")
    parser.add_argument("--fresh", action="store_true", help="with `changed`: rerun areas whose earlier pass still stands")
    parser.add_argument("--dry-run", action="store_true", help="print the areas `changed` picks and exit")
    args = parser.parse_args()
    # Taken before anything runs: an area passes on these files, not on later edits.
    inputs = passes.fingerprint(ROOT, toolchain())
    skipped = {}
    if "changed" in args.areas:
        paths = routing.changed_paths(ROOT)
        routed, notes, unrouted = routing.route(paths, routing.areas_by_test_class(AREAS))
        routed = routed or ["lint"]
        print(f"changed: {len(paths)} files -> {' '.join(routed)}")
        for note in notes:
            print(f"  note: {note}")
        for path in unrouted:
            print(f"  unrouted: {path}")
        if not args.fresh and not args.only:
            for area in routed:
                standing = passes.earlier_pass(ROOT, area, inputs)
                if standing and area not in args.areas and "all" not in args.areas:
                    skipped[area] = standing
                    print(f"  already passed: {area} at {standing['at']} on the same app and tests ({standing['artifacts']})")
        if args.dry_run:
            sys.exit(0)
        args.areas = [a for a in args.areas if a != "changed"] + [a for a in routed if a not in skipped]
        if not args.areas:
            print("PASS every routed area already passed; rerun with --fresh to run them again")
            sys.exit(0)
    areas = []
    for area in args.areas:
        for name in DEFAULT_AREAS if area == "all" else [area]:
            if name not in AREAS and name not in MAC_ONLY_AREAS:
                parser.error(f"unknown area {name!r}")
            if name not in areas:
                areas.append(name)
    only = [only_selector(o) for o in args.only] if args.only else None
    plan = [(step, narrowed(step, only)) for area in areas for step in AREAS.get(area, [])]
    plan = [(step, tests) for step, tests in plan if tests]
    for wanted in only or []:
        if not any(within(t, wanted) or within(wanted, t) for _, tests in plan for t in tests):
            parser.error(f"--only {wanted.split('/', 1)[1]} is not part of {' '.join(areas)}")
    simulator_needed = bool(plan)
    if only:
        areas = [a for a in areas if a not in MAC_ONLY_AREAS]

    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    artifacts = (args.artifacts or ROOT / f".verification-artifacts/verify/{stamp}-{os.getpid()}").resolve()
    artifacts.mkdir(parents=True, exist_ok=True)
    run = Run(artifacts)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    verdict = "FAIL"
    reason = ""
    started = time.monotonic()
    finished = set()
    began = False
    DERIVED_DATA.parent.mkdir(parents=True, exist_ok=True)
    lock = open(DERIVED_DATA.parent / "lock", "w")
    try:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Blocked("another scripts/verify.sh run is using this checkout's build")
        preflight(areas)
        if simulator_needed:
            take_simulator_turn()
            # The wait can be long: count a skip only if it still holds for the files as they are now.
            waited = passes.fingerprint(ROOT, toolchain())
            for area in [a for a in skipped if not passes.earlier_pass(ROOT, a, waited)]:
                print(f"  {area} no longer counts as passed: running it", flush=True)
                del skipped[area]
                areas.append(area)
                plan += [(step, step.tests) for step in AREAS[area]]
                preflight([area])
        (artifacts / "route.txt").write_text("\n".join([
            f"areas={' '.join(areas)} only={' '.join(args.only or ['-'])}",
            sh("git", "-C", str(ROOT), "rev-parse", "HEAD"),
            sh("git", "-C", str(ROOT), "status", "--short") or "clean",
            sh("xcodebuild", "-version").replace("\n", " "),
        ]) + "\n")
        if simulator_needed:
            link_worktree_assets()
            create_simulator(run)
            began = True
            print(f"Simulator {run.device}; building…", flush=True)
            build(run)
        # A failing step does not stop the others; the verdict lists every failure.
        failures = []
        for step, tests in plan:
            print(f"Running {step.name}…", flush=True)
            try:
                run_step(run, step, tests)
                finished.add(step.name)
            except Failed as error:
                failures.append(str(error))
                print(f"  {error}", flush=True)
        host_checks = {
            "lint": [sys.executable, str(ROOT / "scripts/lint_repo.py")],
            "scripts": [sys.executable, "-m", "unittest", "discover", "-s", str(ROOT / "scripts"), "-p", "test_*.py"],
        }
        for name in [a for a in areas if a in MAC_ONLY_AREAS]:
            try:
                if name == "trim-clock":
                    run_trim_clock(run)
                else:
                    run_host_check(run, name, host_checks[name])
            except Failed as error:
                failures.append(str(error))
        if failures:
            raise Failed(" | ".join(failures))
        verdict = "PASS"
    except Blocked as error:
        verdict, reason = "BLOCKED", str(error)
    except Failed as error:
        reason = str(error)
    except KeyboardInterrupt:
        reason = "interrupted"
    except SystemExit as error:
        reason = f"terminated ({error.code})"
    finally:
        run.state.pop("test_env", None)
        process = run.state.pop("console", None)
        if process and process.poll() is None:
            process.terminate()
            process.wait()
        cleanup = delete_simulator(run)
        if "still exists" in cleanup and verdict == "PASS":
            verdict, reason = "FAIL", cleanup
        (artifacts / "cleanup.txt").write_text(cleanup + "\n")
        if began:
            planned = {area: {step.name for step, _ in plan if step in AREAS[area]} for area in areas if area in DEFAULT_AREAS}
            failed = [area for area, steps in planned.items() if steps - finished]
            passed = [area for area in planned if area not in failed]
            # Part of an area is not a pass of it, and neither is a run whose files changed since it
            # started: this process may hold an older list of tests than the one now on disk.
            if only or waited != inputs or passes.fingerprint(ROOT, toolchain()) != inputs:
                passed = []
            for files in {inputs, waited}:
                passes.update(ROOT, files, passed, failed, artifacts)
        fcntl.flock(lock, fcntl.LOCK_UN)
        report(run, areas, verdict, skipped)
        print(f"total: {round(time.monotonic() - started)} s; {cleanup}")
        print(f"{verdict}{' ' + reason if reason else ''}")
        print(f"Artifacts: {artifacts}")
    sys.exit({"PASS": 0, "FAIL": 1, "BLOCKED": 3}[verdict])


if __name__ == "__main__":
    main()
