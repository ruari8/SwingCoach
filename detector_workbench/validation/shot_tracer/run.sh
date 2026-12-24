#!/bin/sh
# Draws shot tracers for a folder of saved down-the-line clips on this Mac
# with the app's own code. See docs/FRONTEND.md.
#
# Usage: detector_workbench/validation/shot_tracer/run.sh <clips-folder> <out-dir> [timeScale]
#   timeScale: how many times slower than real time the clips play (default 8,
#   a 240 fps capture).
set -e
if [ $# -lt 2 ]; then
  sed -n '2,8p' "$0"
  exit 2
fi
CLIPS="$1"; OUT="$2"; SCALE="${3:-8}"
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
BUILD="${TMPDIR:-/tmp}/swingcoach-tracer-harness"
mkdir -p "$BUILD" "$OUT"
cd "$ROOT"
for model in SwingPositionTCN SwingObjectsYOLO11n; do
  [ -d "$BUILD/$model.mlmodelc" ] || xcrun coremlcompiler compile "SwingCoach/MLModels/$model.mlpackage" "$BUILD/" >/dev/null
done
swiftc -O -parse-as-library -suppress-warnings -o "$BUILD/harness" \
  SwingCoach/Models/SwingPositions/SwingPositions.swift \
  SwingCoach/Models/SwingPositions/SwingPositionAnalyzer.swift \
  SwingCoach/Models/GolfObjectDetector.swift \
  SwingCoach/Models/ShotTracer/BallFlight.swift \
  SwingCoach/Models/ShotTracer/MovingDots.swift \
  SwingCoach/Models/ShotTracer/BallFollower.swift \
  SwingCoach/Models/ShotTracer/ShotTracer.swift \
  SwingCoach/Models/ShotTracer/ShotTracerReader.swift \
  detector_workbench/validation/shot_tracer/harness.swift
set --
for ext in mp4 MP4 mov MOV; do
  for f in "$CLIPS"/*."$ext"; do
    [ -e "$f" ] && set -- "$@" "$f"
  done
done
"$BUILD/harness" "$BUILD/SwingPositionTCN.mlmodelc" "$BUILD/SwingObjectsYOLO11n.mlmodelc" "$SCALE" "$OUT" "$@"
