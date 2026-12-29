#!/bin/sh
# Records a Conversation with Claude as a SprigCore test fixture, through the very Backend sprig
# uses. Keep messages tiny; the model defaults to Haiku. Each MESSAGE is one turn, sent on the
# model named before it; a --model between messages records a model switch.
#
# On the Plan (the default) it records what the real `claude` CLI prints, through PlanBackend (same
# arguments, API-key variables removed), into NAME.jsonl. Re-record those fixtures when Claude Code
# updates: they are what catches a format change.
#
# With --api it records the Messages API's responses to APIKeyBackend's requests into NAME.http.
# This is billed to the key. The key is $ANTHROPIC_API_KEY when set, else asked for without being
# shown; it reaches the tool in its environment, never on a command line. --key KEY uses KEY
# instead: only for a made-up or revoked key, to record an invalid key.
#
# --env NAME=VALUE passes one variable along, to record a problem without touching the real login
# or network: CLAUDE_CONFIG_DIR=<empty folder> is logged out (Plan), and
# HTTPS_PROXY=http://127.0.0.1:9 (a closed port) is offline (both).
#
# Usage: scripts/capture-fixture.sh [--api [--key KEY]] [--env NAME=VALUE ...] NAME [--model haiku|sonnet|opus] MESSAGE [[--model ...] MESSAGE...]
# Writes Packages/SprigCore/Tests/SprigCoreTests/Fixtures/NAME.jsonl (or NAME.http) and prints the
# answers.
set -eu
cd "$(dirname "$0")/.."
usage="usage: scripts/capture-fixture.sh [--api [--key KEY]] [--env NAME=VALUE ...] NAME [--model haiku|sonnet|opus] MESSAGE [[--model ...] MESSAGE...]"
api=""
key=""
if [ "${1:-}" = "--api" ]; then
    api="--api"
    shift
    if [ "${1:-}" = "--key" ]; then
        [ $# -ge 2 ] || { echo "$usage" >&2; exit 2; }
        key=$2
        shift 2
    fi
fi
extra=""
while [ "${1:-}" = "--env" ]; do
    case "${2:-}" in
        CLAUDE_CONFIG_DIR=* | HTTPS_PROXY=* | HTTP_PROXY=*) ;;
        *) echo "capture-fixture: --env takes CLAUDE_CONFIG_DIR, HTTPS_PROXY or HTTP_PROXY" >&2; exit 2 ;;
    esac
    extra="$extra $2"
    shift 2
done
if [ $# -lt 2 ]; then
    echo "$usage" >&2
    exit 2
fi
name=$1
shift
fixture="$PWD/Packages/SprigCore/Tests/SprigCoreTests/Fixtures/$name.jsonl"
if [ -n "$api" ]; then
    fixture="$PWD/Packages/SprigCore/Tests/SprigCoreTests/Fixtures/$name.http"
    if [ -z "$key" ]; then key=${ANTHROPIC_API_KEY:-}; fi
    if [ -z "$key" ]; then
        printf 'API key (not shown): ' >&2
        stty -echo 2>/dev/null || true
        IFS= read -r key || true
        stty echo 2>/dev/null || true
        echo >&2
    fi
    [ -n "$key" ] || { echo "capture-fixture: no API key" >&2; exit 2; }
fi
swift build --quiet --package-path Packages/SprigCore --product capture-fixture
bin=$(swift build --package-path Packages/SprigCore --show-bin-path)
# Run with what launchd gives an app opened from Finder, so nothing from this shell (such as a
# parent Claude Code session's variables) reaches the CLI. $extra is split on purpose: one
# NAME=VALUE word each, checked above. The key goes through the environment, and only with --api.
# shellcheck disable=SC2086
exec env -i HOME="$HOME" USER="$USER" LOGNAME="${LOGNAME:-$USER}" SHELL="${SHELL:-/bin/zsh}" \
    TMPDIR="${TMPDIR:-/tmp/}" PATH=/usr/bin:/bin:/usr/sbin:/sbin ${api:+"SPRIG_CAPTURE_API_KEY=$key"} $extra \
    "$bin/capture-fixture" $api "$fixture" "$@"
