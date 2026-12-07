#!/usr/bin/env bash
set -euo pipefail

LABEL="com.roon-volume.daemon"
DOMAIN="gui/$(id -u)"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
APP="/Applications/Volume for Roon.app"
LEGACY_APP="/Applications/RoonVolume.app"
APP_SUPPORT="$HOME/Library/Application Support/RoonVolume"

echo "==> Quitting Volume for Roon..."
osascript -e 'quit app "Volume for Roon"' >/dev/null 2>&1 || true
pkill -x RoonVolume >/dev/null 2>&1 || true

echo "==> Stopping LaunchAgent..."
launchctl bootout "$DOMAIN" "$PLIST" >/dev/null 2>&1 || true

echo "==> Removing LaunchAgent..."
rm -f "$PLIST"

echo "==> Removing app bundle..."
"$APP/Contents/MacOS/RoonVolume" --unregister-login-item >/dev/null 2>&1 || true
rm -rf "$APP" "$LEGACY_APP"

if [ "${1:-}" = "--delete-settings" ]; then
  echo "==> Removing settings, Roon pairing state and the log..."
  rm -rf "$APP_SUPPORT"
  rm -f "$HOME/Library/Logs/roon-volume.log"
else
  echo "==> Keeping settings and Roon pairing state at:"
  echo "    $APP_SUPPORT"
  echo "    Pass --delete-settings to remove them too."
fi

echo "Uninstalled Volume for Roon."
