#!/bin/sh
# Build the app and (re)launch it. Usage: scripts/run.sh
set -eu
cd "$(dirname "$0")/.."
scripts/build.sh
app="$PWD/build/Build/Products/Debug/sprig.app"
# Quit a running copy of this build.
pkill -f "$app/Contents/MacOS/sprig" 2>/dev/null && sleep 0.5 || true
# `open` makes the app its own responsible process, so it gets its own permissions, not the terminal's.
open "$app"
echo "running $app"
echo "logs: log stream --level debug --predicate 'subsystem == \"app.sprig\"'"
