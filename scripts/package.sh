#!/bin/sh
# Build the sprig that people download: a Release build signed with sprig's own certificate, in a
# disk image with a link to Applications. Prints its version and SHA-256. Changes nothing outside
# ./build and doesn't touch the installed sprig.
# Usage: scripts/package.sh
#
# To publish it, bump MARKETING_VERSION in project.yml, run this on main and attach build/sprig.dmg to
# a GitHub release named v<version>. Keep the file name: the website links to
# releases/latest/download/sprig.dmg.
#
# It needs the certificate (scripts/make-signing-cert.sh) and stops without it. Every release has to
# use the same one, or macOS forgets people's Accessibility permission when they update. The
# certificate isn't Apple's, so the app isn't notarised and macOS blocks it until it's approved under
# Privacy & Security in System Settings.
set -eu
cd "$(dirname "$0")/.."
scripts/sign.sh --check
# Stripped, because debug symbols carry the paths of the Mac it was built on.
SPRIG_CONFIGURATION=Release scripts/build.sh DEPLOYMENT_POSTPROCESSING=YES STRIP_INSTALLED_PRODUCT=YES STRIP_STYLE=non-global
app="$PWD/build/Build/Products/Release/sprig.app"
image="$PWD/build/sprig.dmg"
if grep -rqaF "$HOME/" "$app"; then
    echo "package: $app still contains paths from $HOME; nothing packaged" >&2
    exit 1
fi

staging=$(mktemp -d -t sprig-package)
trap 'rm -rf "$staging"' EXIT
chmod 755 "$staging"
ditto "$app" "$staging/sprig.app"
ln -s /Applications "$staging/Applications"
codesign --verify --strict --deep "$staging/sprig.app"
hdiutil create -quiet -ov -volname sprig -fs APFS -format ULFO -srcfolder "$staging" "$image"
hdiutil verify -quiet "$image"

version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app/Contents/Info.plist")
echo "packaged sprig $version: $image"
shasum -a 256 "$image" | cut -d' ' -f1
