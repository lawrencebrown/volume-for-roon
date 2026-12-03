#!/usr/bin/env bash
set -euo pipefail

LOG="$HOME/Library/Logs/roon-volume.log"

if [ "${1:-}" = "-f" ]; then
  tail -f "$LOG"
else
  tail -n "${1:-120}" "$LOG"
fi
