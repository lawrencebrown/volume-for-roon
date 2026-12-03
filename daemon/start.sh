#!/bin/bash
# Wrapper so launchd can start the daemon with a clean path and no spaces issues
cd "$(dirname "$0")"
exec node daemon.js
