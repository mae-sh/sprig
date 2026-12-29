#!/bin/sh
# Build sprig for real use, sign it with sprig's own certificate, and install it in /Applications,
# replacing the copy there. Then quit any running sprig and open the installed one.
# Usage: scripts/install.sh
#
# It needs the certificate (scripts/make-signing-cert.sh makes it once) with its keychain unlocked,
# and stops without them: macOS would forget the permissions of an ad-hoc build at the next one.
set -eu
cd "$(dirname "$0")/.."
scripts/sign.sh --check
SPRIG_CONFIGURATION=Release scripts/build.sh
built="$PWD/build/Build/Products/Release/sprig.app"
installed=/Applications/sprig.app
# Only ever replace sprig itself.
if [ -e "$installed" ]; then
    id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$installed/Contents/Info.plist" 2>/dev/null || true)
    [ "$id" = app.sprig ] || { echo "install: $installed is some other app ($id); nothing changed" >&2; exit 1; }
fi
# Copied beside the old one first, so a failed copy leaves that one in place.
new=/Applications/.sprig-new.app
rm -rf "$new"
trap 'rm -rf "$new"' EXIT
ditto "$built" "$new"
codesign --verify --strict --deep "$new"
pkill -f '/sprig\.app/Contents/MacOS/sprig$' 2>/dev/null && sleep 1 || true
rm -rf "$installed"
mv "$new" "$installed"
open "$installed"
echo "installed and running $installed"
