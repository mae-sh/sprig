#!/bin/sh
# Generate the Xcode project, build into ./build and sign it with sprig's own certificate
# (scripts/sign.sh), so the Accessibility permission survives rebuilds. Without the certificate
# (scripts/make-signing-cert.sh makes it once) or with its keychain locked, the build stays
# ad-hoc, as Xcode signs it, and says so. Fails on any compiler warning.
# Usage: scripts/build.sh [extra xcodebuild arguments]
# SPRIG_CONFIGURATION=Release builds the version scripts/install.sh installs; Debug otherwise.
set -eu
cd "$(dirname "$0")/.."
configuration=${SPRIG_CONFIGURATION:-Debug}
xcodegen generate --quiet
log=build/xcodebuild.log
mkdir -p build
if ! xcodebuild -project sprig.xcodeproj -scheme sprig -configuration "$configuration" -destination 'platform=macOS,arch=arm64' -derivedDataPath build "$@" build >"$log" 2>&1; then
    grep -E 'error:|warning:' "$log" | sort -u || tail -20 "$log"
    echo "build failed (full log: $log)" >&2
    exit 1
fi
# Every macOS app target gets the App Intents notice; it is not about our code.
if grep -i 'warning: ' "$log" | grep -v 'appintentsmetadataprocessor.*Metadata extraction skipped' | sort -u | grep .; then
    echo "build has warnings (full log: $log)" >&2
    exit 1
fi
app="$PWD/build/Build/Products/$configuration/sprig.app"
if scripts/sign.sh --check 2>"$log.sign"; then
    scripts/sign.sh "$app"
else
    cat "$log.sign" >&2
    echo "build: $app is signed ad-hoc, so macOS asks for Accessibility again after this build" >&2
fi
rm -f "$log.sign"
