#!/usr/bin/env python3
"""Automated grading (0-10 per run), exactly as pre-registered. One Simulator at a time.

Usage: grade.py <run-id>... | grade.py --reference <T1|T2> <tree>   (probe validation)
"""
import json
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

E = Path(__file__).resolve().parents[1]
DEVICE_TYPE = "com.apple.CoreSimulator.SimDeviceType.iPhone-17"
REGRESSION = {
    "T1": ["SwingCoachTests/SwingTempoTests", "SwingCoachTests/SwingCoachingTests",
           "SwingCoachTests/CoachingContractTests", "SwingCoachUITests/SwingCoachingUITests"],
    "T2": ["SwingCoachTests/SwingTempoTests", "SwingCoachUITests/SwingCoachingUITests",
           "SwingCoachUITests/CaptureControlsUITests/testManualModeIsHiddenUntilTurnedOnInSettings"],
}
PROBES = {
    "T1": {"AblationProbeT1Tests/testP1_thresholdIsFive": 0.5, "AblationProbeT1Tests/testP2_nilBelowThresholdAndPresentAtIt": 1,
           "AblationProbeT1Tests/testP3_identicalRatiosHaveNoSpread": 1,
           "AblationProbeT1Tests/testP4_lowConfidenceAndExcludedSwingsDoNotCount": 1,
           "AblationProbeT1Tests/testP5_oneOddSwingDoesNotDominate": 1, "AblationProbeT1Tests/testP6_widerSessionsReadLarger": 0.5,
           "AblationProbeT1Tests/testP7_orderDoesNotMatter": 0.5, "AblationProbeT1Tests/testP8_alwaysFiniteAndNonNegative": 0.5,
           "AblationProbeT1Tests/testP9_onlyTrendSamplesCountTowardTheThreshold": 1,
           "AblationProbeT1UITests/testU1_consistencyShowsWithFiveConfidentSwings": 1.5,
           "AblationProbeT1UITests/testU2_consistencyHiddenWithFourConfidentSwings": 0.5},
    "T2": {"AblationProbeT2UITests/testU1_settingExistsAndDefaultsOn": 2, "AblationProbeT2UITests/testU2_offHidesTempoInSwingInfo": 2,
           "AblationProbeT2UITests/testU3_offHidesTempoInSessionReview": 2, "AblationProbeT2UITests/testU4_defaultStillShowsTempo": 1,
           "AblationProbeT2UITests/testU5_turningItOffInSettingsHidesTempoAtOnce": 2},
}


def sh(*cmd, cwd=None, log=None):
    if log:
        with open(log, "a") as out:
            return subprocess.run(cmd, cwd=cwd, stdout=out, stderr=subprocess.STDOUT).returncode
    return subprocess.run(cmd, cwd=cwd, capture_output=True, text=True)


def results(xcresult):
    raw = sh("xcrun", "xcresulttool", "get", "test-results", "tests", "--path", str(xcresult))
    if raw.returncode:
        return {}
    cases = {}

    def walk(node, suite=None):
        if node.get("nodeType") == "Test Suite":
            suite = node["name"]
        elif node.get("nodeType") == "Test Case":
            cases[f"{suite}/{node['name'].removesuffix('()')}"] = node.get("result")
        for child in node.get("children", []):
            walk(child, suite)

    for node in json.loads(raw.stdout)["testNodes"]:
        walk(node)
    return cases


def xctest(tree, device, selectors, name, out):
    dd = out / "DerivedData"
    build = sh("xcodebuild", "-project", "SwingCoach.xcodeproj", "-scheme", "SwingCoach", "-destination",
               f"platform=iOS Simulator,id={device}", "-derivedDataPath", str(dd), "CODE_SIGNING_ALLOWED=NO",
               "build-for-testing", cwd=tree, log=out / f"{name}-build.log")
    if build:
        return False, {}
    bundle = out / f"{name}.xcresult"
    shutil.rmtree(bundle, ignore_errors=True)
    sh("xcodebuild", "-project", "SwingCoach.xcodeproj", "-scheme", "SwingCoach", "-destination",
       f"platform=iOS Simulator,id={device}", "-derivedDataPath", str(dd), "-resultBundlePath", str(bundle),
       *[f"-only-testing:{s}" for s in selectors], "test-without-building", cwd=tree, log=out / f"{name}-test.log")
    return True, results(bundle)


def touched_test_classes(diff, tree):
    """XCTestCase classes declared in test files the replicate added or changed."""
    classes = set()
    for path in set(re.findall(r"^\+\+\+ b/(SwingCoach(?:UI)?Tests/\S+\.swift)$", diff, re.M)):
        file = tree / path
        if file.exists():
            for name in re.findall(r"class (\w+)\s*:\s*XCTestCase", file.read_text()):
                classes.add(f"{path.split('/')[0]}/{name}")
    return sorted(classes)


def grade(task, tree, out, diff=""):
    out.mkdir(parents=True, exist_ok=True)
    lint = sh(sys.executable, "scripts/lint_repo.py", cwd=tree)
    (out / "lint.txt").write_text(lint.stdout)
    device = sh("xcrun", "simctl", "create", f"Ablation grade {out.name}", DEVICE_TYPE).stdout.strip()
    try:
        sh("xcrun", "simctl", "boot", device)
        own = [c for c in touched_test_classes(diff, tree) if not c.split("/")[1].startswith("AblationProbe")]
        built, regression = xctest(tree, device, REGRESSION[task] + own, "regression", out)
        for probe in (E / "probes" / task).glob("*.swift"):
            target = "SwingCoachUITests" if probe.stem.endswith("UITests") else "SwingCoachTests"
            shutil.copy(probe, tree / target / probe.name)
        probe_selectors = sorted({f"{'SwingCoachUITests' if 'UITests' in k else 'SwingCoachTests'}/{k.split('/')[0]}"
                                  for k in PROBES[task]})
        probes_built, probes = xctest(tree, device, probe_selectors, "probes", out)
    finally:
        sh("xcrun", "simctl", "shutdown", device)
        sh("xcrun", "simctl", "delete", device)
        shutil.rmtree(out / "DerivedData", ignore_errors=True)
    regression_ok = built and bool(regression) and all(r == "Passed" for r in regression.values())
    probe_points = sum(w for k, w in PROBES[task].items() if probes.get(k) == "Passed")
    score = 0.0 if not built else probe_points + (0.5 if regression_ok else 0) + (0.5 if lint.returncode == 0 else 0)
    record = {"task": task, "built": built, "lint_pass": lint.returncode == 0, "regression_pass": regression_ok,
              "regression": regression, "own_test_classes": own, "probes_built": probes_built, "probes": probes,
              "probe_points": probe_points, "automated_score": round(score, 2)}
    (out / "result.json").write_text(json.dumps(record, indent=2))
    return record


def main():
    if sys.argv[1] == "--reference":
        task, tree = sys.argv[2], Path(sys.argv[3])
        print(json.dumps(grade(task, tree, E / "grades" / f"reference-{task}-{int(time.time())}"), indent=2))
        return
    for run_id in sys.argv[1:]:
        task = run_id.split("-")[0]
        src = E / "runs" / run_id / "repo"
        tree = E / "grades" / run_id / "tree"
        shutil.rmtree(tree, ignore_errors=True)
        shutil.copytree(src, tree, symlinks=True)
        diff = (E / "runs" / run_id / "diff.patch").read_text()
        record = grade(task, tree, E / "grades" / run_id, diff)
        shutil.rmtree(tree, ignore_errors=True)
        print(run_id, record["automated_score"], flush=True)


if __name__ == "__main__":
    main()
