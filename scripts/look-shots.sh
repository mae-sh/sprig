#!/bin/sh
# Screenshots of sprig's screens, for reviewing looks. Builds Debug (scripts/build.sh), then starts it
# once per shot in look mode (SPRIG_LOOK, see App/Look/LookShots.swift): canned content on a scripted
# Backend and Selection, no Claude Code process, settings kept apart from the real ones. Each shot's
# window is filmed with screencapture, which needs Screen Recording for the app running this script.
#
# Usage: scripts/look-shots.sh OUTDIR [SHOT...]
# Shots: ask answer actions explain rewrite problem settings setup suggestions search switches calculator
# confirm clips (default: all). OUTDIR gets SHOT.png for each. SPRIG_SHOTS_APP=PATH uses a Debug app already built.
set -eu
cd "$(dirname "$0")/.."
out=$1
shift
shots=${*:-ask answer actions explain rewrite problem settings setup suggestions search switches calculator confirm clips}
mkdir -p "$out"

app=${SPRIG_SHOTS_APP:-}
if [ -z "$app" ]; then
    scripts/build.sh
    app="$PWD/build/Build/Products/Debug/sprig.app"
fi
log=$(mktemp -t sprig-look)
trap 'rm -f "$log"' EXIT

for shot in $shots; do
    SPRIG_LOOK=$shot "$app/Contents/MacOS/sprig" >"$log" 2>/dev/null &
    pid=$!
    window=""
    tries=0
    while [ -z "$window" ] && [ $tries -lt 100 ]; do
        window=$(sed -n 's/^look-ready //p' "$log")
        [ -n "$window" ] || { sleep 0.1; tries=$((tries + 1)); }
    done
    if [ -z "$window" ] || [ "$window" = 0 ]; then
        echo "$shot: no window" >&2
    else
        screencapture -x -l "$window" "$out/$shot.png"
        echo "$out/$shot.png"
    fi
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
done
