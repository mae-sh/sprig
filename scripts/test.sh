#!/bin/sh
# Run SprigCore's tests. Warnings are errors here too. Usage: scripts/test.sh [swift test arguments]
set -eu
cd "$(dirname "$0")/.."
exec swift test --package-path Packages/SprigCore "$@"
