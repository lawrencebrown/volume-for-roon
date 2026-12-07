#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
APP_SUPPORT="$HOME/Library/Application Support/RoonVolume"
LOG_DIR="$HOME/Library/Logs"
LAUNCHAGENTS="$HOME/Library/LaunchAgents"
PLIST_SRC="$DIR/launchagent/com.roon-volume.daemon.plist"
PLIST_DEST="$LAUNCHAGENTS/com.roon-volume.daemon.plist"
APP_BUNDLE="$DIR/Volume for Roon.app"
APP_MACOS="$APP_BUNDLE/Contents/MacOS"
APP_RESOURCES="$APP_BUNDLE/Contents/Resources"
SETTINGS="$APP_SUPPORT/settings.json"
LABEL="com.roon-volume.daemon"
DOMAIN="gui/$(id -u)"

fail() {
  echo "ERROR: $*" >&2
  exit 1
}

need_command() {
  command -v "$1" >/dev/null 2>&1 || fail "Missing required command: $1"
}

echo "==> Checking requirements..."
for cmd in node npm swiftc launchctl plutil codesign curl; do
  need_command "$cmd"
done

MACOS_MAJOR="$(sw_vers -productVersion | awk -F. '{print $1}')"
if [ "${MACOS_MAJOR:-0}" -lt 13 ]; then
  fail "macOS 13 or newer is required."
fi

xcode-select -p >/dev/null 2>&1 || fail "Xcode Command Line Tools are required. Run: xcode-select --install"
NODE_PATH="$(command -v node)"
echo "   Node: $NODE_PATH"

echo ""
echo "==> Creating user folders..."
mkdir -p "$APP_SUPPORT" "$LOG_DIR" "$LAUNCHAGENTS"

if [ ! -f "$SETTINGS" ]; then
  cat > "$SETTINGS" <<'JSON'
{
  "selectedZoneId": null,
  "selectedOutputId": null,
  "selectedZoneName": null,
  "zoneMatchMode": "exact",
  "volumeStep": 5,
  "openAtLogin": false
}
JSON
  echo "   Wrote default settings: $SETTINGS"
else
  echo "   Keeping existing settings: $SETTINGS"
fi

echo ""
echo "==> Installing Node dependencies..."
cd "$DIR/daemon"
npm ci

echo ""
echo "==> Checking daemon syntax..."
npm run check

echo ""
echo "==> Compiling Swift menu bar app..."
cd "$DIR/app"
mkdir -p "$APP_MACOS" "$APP_RESOURCES"
swiftc RoonVolume.swift RoonModels.swift VolumeDisplay.swift \
  -parse-as-library \
  -o "$APP_MACOS/RoonVolume" \
  -framework Cocoa \
  -framework ServiceManagement \
  -framework SwiftUI
cp Info.plist "$APP_BUNDLE/Contents/Info.plist"
cp -R "$DIR/app/Resources/." "$APP_RESOURCES/"
mkdir -p "$APP_RESOURCES/daemon"
cp "$DIR/daemon/daemon.js" "$DIR/daemon/package.json" "$DIR/daemon/package-lock.json" "$APP_RESOURCES/daemon/"
cp -R "$DIR/daemon/lib" "$DIR/daemon/node_modules" "$APP_RESOURCES/daemon/"
codesign --force --deep --sign - "$APP_BUNDLE"
echo "   Built: $APP_BUNDLE"

echo ""
echo "==> Installing menu bar app to /Applications..."
pkill -x RoonVolume >/dev/null 2>&1 || true
rm -rf /Applications/RoonVolume.app "/Applications/Volume for Roon.app"
cp -R "$APP_BUNDLE" "/Applications/Volume for Roon.app"
echo "   Installed: /Applications/Volume for Roon.app"

echo ""
echo "==> Installing LaunchAgent..."
sed \
  -e "s|DAEMON_DIR|/Applications/Volume for Roon.app/Contents/Resources/daemon|g" \
  -e "s|NODE_PATH|$NODE_PATH|g" \
  -e "s|HOME_DIR|$HOME|g" \
  "$PLIST_SRC" > "$PLIST_DEST"
plutil -lint "$PLIST_DEST" >/dev/null
echo "   Installed: $PLIST_DEST"

echo ""
echo "==> Restarting daemon..."
launchctl bootout "$DOMAIN" "$PLIST_DEST" >/dev/null 2>&1 || true
launchctl bootstrap "$DOMAIN" "$PLIST_DEST"
launchctl kickstart -k "$DOMAIN/$LABEL"
echo "   Daemon launch requested."

echo ""
echo "==> Opening Volume for Roon..."
open "/Applications/Volume for Roon.app"

echo ""
echo "==> Verifying daemon health..."
sleep 2
if curl -fsS --max-time 2 http://127.0.0.1:7878/health >/dev/null; then
  echo "   Daemon HTTP health OK."
else
  echo "   Daemon did not respond yet. Recent logs:"
  tail -n 80 "$LOG_DIR/roon-volume.log" 2>/dev/null || true
  exit 1
fi

# Every request but /health needs the private token. Send it on stdin so it
# does not show in the process list.
token_header() {
  printf 'X-Roon-Volume-Token: %s' "$(cat "$APP_SUPPORT/api-token" 2>/dev/null)"
}

STATUS=""
for _ in 1 2 3 4 5; do
  STATUS="$(token_header | curl -fsS --max-time 2 -H @- http://127.0.0.1:7878/status || true)"
  if echo "$STATUS" | grep -q '"paired":true'; then
    break
  fi
  sleep 2
done
echo ""
echo "==> Install summary"
if echo "$STATUS" | grep -q '"ok":true'; then
  echo "   Ready: Roon is connected and the selected zone is available."
elif echo "$STATUS" | grep -q '"roonAuthorization":true'; then
  echo "   Action needed: open Roon -> Settings -> Extensions and enable Volume for Roon."
elif echo "$STATUS" | grep -q '"zoneSelection":true'; then
  echo "   Action needed: use the Volume for Roon setup window to choose a zone."
elif echo "$STATUS" | grep -q '"zoneMissing":true'; then
  echo "   Action needed: the selected zone was not found. Open Settings from the menu bar."
else
  echo "   Installed. Open Settings from the menu bar for diagnostics and Quit."
fi

echo ""
echo "Useful commands:"
echo "   ./doctor.sh"
echo "   ./restart.sh"
echo "   ./logs.sh"
