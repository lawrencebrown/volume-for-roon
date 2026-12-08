#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/roon-volume-check.XXXXXX")"
trap 'rm -rf "$BUILD_DIR"' EXIT

echo "==> Daemon"
npm --prefix "$DIR/daemon" run check
npm --prefix "$DIR/daemon" audit --omit=dev

echo "==> Swift models"
swiftc \
  "$DIR/app/VolumeDisplay.swift" \
  "$DIR/app/RoonModels.swift" \
  "$DIR/app/test/VolumeDisplayTests.swift" \
  -o "$BUILD_DIR/VolumeDisplayTests"
"$BUILD_DIR/VolumeDisplayTests"

echo "==> Swift app"
swiftc \
  "$DIR/app/RoonVolume.swift" \
  "$DIR/app/SetupGuide.swift" \
  "$DIR/app/JourneySimulator.swift" \
  "$DIR/app/MiniPlayer.swift" \
  "$DIR/app/RoonModels.swift" \
  "$DIR/app/VolumeDisplay.swift" \
  -parse-as-library \
  -warnings-as-errors \
  -o "$BUILD_DIR/RoonVolume" \
  -framework Cocoa \
  -framework ServiceManagement \
  -framework SwiftUI

echo "==> Files"
plutil -lint "$DIR/app/Info.plist" "$DIR/launchagent/com.roon-volume.daemon.plist"
bash -n "$DIR/install.sh" "$DIR/doctor.sh" "$DIR/restart.sh" "$DIR/logs.sh" "$DIR/uninstall.sh"
bash -n "$DIR/release.sh"
node --check "$DIR/packaging/check-helper.cjs"
if git -C "$DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  git -C "$DIR" diff --check
fi

echo "All checks passed"
