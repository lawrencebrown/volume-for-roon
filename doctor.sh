#!/usr/bin/env bash
set -u

LABEL="com.roon-volume.daemon"
DOMAIN="gui/$(id -u)"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
APP="/Applications/Volume for Roon.app"
SETTINGS="$HOME/Library/Application Support/RoonVolume/settings.json"
LOG="$HOME/Library/Logs/roon-volume.log"

ok() { echo "OK: $*"; }
warn() { echo "WARN: $*"; }
fail() { echo "FAIL: $*"; }

echo "Volume for Roon Doctor"
echo "======================"

for cmd in node npm swiftc launchctl curl; do
  if command -v "$cmd" >/dev/null 2>&1; then ok "$cmd found"; else fail "$cmd missing"; fi
done

[ -d "$APP" ] && ok "App installed at $APP" || warn "App not installed at $APP"
[ -f "$PLIST" ] && ok "LaunchAgent plist exists" || fail "LaunchAgent plist missing: $PLIST"
[ -f "$SETTINGS" ] && ok "Settings exist: $SETTINGS" || warn "Settings missing: $SETTINGS"

if launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; then
  ok "LaunchAgent is loaded"
else
  fail "LaunchAgent is not loaded"
fi

if RESPONSE="$(curl -fsS --max-time 2 http://127.0.0.1:7878/health 2>/dev/null)"; then
  ok "Daemon health endpoint responded"
  echo "$RESPONSE"
else
  fail "Daemon health endpoint did not respond"
fi

# Every request but /health needs the private token. Send it on stdin so it
# does not show in the process list.
TOKEN_FILE="$HOME/Library/Application Support/RoonVolume/api-token"
if RESPONSE="$(printf 'X-Roon-Volume-Token: %s' "$(cat "$TOKEN_FILE" 2>/dev/null)" \
    | curl -fsS --max-time 2 -H @- http://127.0.0.1:7878/status 2>/dev/null)"; then
  ok "Daemon status endpoint responded"
  echo "$RESPONSE"
else
  fail "Daemon status endpoint did not respond"
fi

echo ""
echo "Recent logs:"
tail -n 60 "$LOG" 2>/dev/null || warn "No log file found at $LOG"
