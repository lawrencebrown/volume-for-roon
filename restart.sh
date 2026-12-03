#!/usr/bin/env bash
set -euo pipefail

LABEL="com.roon-volume.daemon"
DOMAIN="gui/$(id -u)"

launchctl kickstart -k "$DOMAIN/$LABEL"
echo "Restarted $LABEL"
