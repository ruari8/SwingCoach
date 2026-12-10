#!/bin/bash
# Ruari's iPhone 17: build, install over the existing app, launch, and copy app data off.
#
#   scripts/phone.sh check            is the phone connected and usable right now?
#   scripts/phone.sh run              build signed Debug, install over the existing app, launch
#   scripts/phone.sh pull <out-dir>   copy CaptureDiagnostics and swing_library.json off the phone
#
# Run `check` first: the phone may be locked or unplugged, and prompts on it need a person.
# There is deliberately no uninstall: it deletes Ruari's swings. For test runs, launch with
# -sandbox-data <name> (see AppDataRoot.swift) so test swings stay out of the real library.
# Pull diagnostics before installing a new build; they rotate.
set -euo pipefail

XCODE_ID=00008150-001838EE36F8401C
DEVICE_ID=CD21BEF7-8C46-5763-8024-1312A7C79D5F
BUNDLE=Pear.ai.SwingCoach
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DD="${DERIVED_DATA:-/tmp/swingcoach-device-dd}"

check() {
  local line
  line="$(xcrun devicectl list devices 2>/dev/null | grep -E "$XCODE_ID|$DEVICE_ID" || true)"
  if [[ -z "$line" ]]; then
    echo "BLOCKED phone not listed by devicectl; ask Ruari to connect and unlock it" >&2
    exit 3
  fi
  # Whole words, negatives first: "unavailable" contains "available" and "disconnected" contains "connected".
  if grep -qwE "unavailable|disconnected" <<<"$line" || ! grep -qE "(^|[[:space:]])(connected|available \(paired\))([[:space:]]|$)" <<<"$line"; then
    echo "BLOCKED phone listed but not available: $line" >&2
    exit 3
  fi
  echo "phone ready: $line"
}

case "${1:-}" in
  check)
    check
    ;;
  run)
    check
    xcodebuild -project "$ROOT/SwingCoach.xcodeproj" -scheme SwingCoach -configuration Debug \
      -destination "id=$XCODE_ID" -derivedDataPath "$DD" -allowProvisioningUpdates build
    xcrun devicectl device install app --device "$XCODE_ID" "$DD/Build/Products/Debug-iphoneos/SwingCoach.app"
    xcrun devicectl device process launch --device "$XCODE_ID" --terminate-existing "$BUNDLE"
    ;;
  pull)
    out="${2:?usage: scripts/phone.sh pull <out-dir>}"
    check
    mkdir -p "$out"
    failed=0
    xcrun devicectl device copy from --device "$DEVICE_ID" --domain-type appDataContainer \
      --domain-identifier "$BUNDLE" --source 'Library/Application Support/CaptureDiagnostics' \
      --destination "$out/CaptureDiagnostics" --json-output "$out/copy-result.json" || { echo "no CaptureDiagnostics copied" >&2; failed=1; }
    xcrun devicectl device copy from --device "$DEVICE_ID" --domain-type appDataContainer \
      --domain-identifier "$BUNDLE" --source Documents/swing_library.json --destination "$out/swing_library.json" || { echo "no swing_library.json copied" >&2; failed=1; }
    echo "swing_library.json createdAt is seconds since 2001-01-01 UTC"
    exit "$failed"
    ;;
  *)
    sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
    exit 2
    ;;
esac
