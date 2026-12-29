#!/bin/sh
# Sign a built sprig.app inside-out with hardened runtime, with sprig's own certificate.
# Usage: scripts/sign.sh APP
# scripts/sign.sh --check only finds the identity: it prints why it can't be used and exits 1, so
# scripts/build.sh can keep the build ad-hoc instead.
#
# The identity is the one named "sprig" in the keychain scripts/make-signing-cert.sh makes:
#   SPRIG_SIGNING_KEYCHAIN (default ~/Library/Keychains/sprig-signing.keychain-db)
# Ad-hoc signatures are tied to one build, so macOS forgets the Accessibility permission at every
# rebuild. The certificate keeps the designated requirement the same: identifier "app.sprig" and
# the certificate.
set -eu
cd "$(dirname "$0")/.."

app=
case ${1:-} in
    --check) ;;
    *) app=${1:-} ;;
esac
[ "${1:-}" = --check ] || [ -d "$app/Contents" ] || { echo "usage: scripts/sign.sh APP | --check" >&2; exit 1; }

keychain=${SPRIG_SIGNING_KEYCHAIN:-$HOME/Library/Keychains/sprig-signing.keychain-db}

# Finds the identity, or says in `problem` why it can't be used.
identity=
problem=
find_identity() {
    [ -f "$keychain" ] || { problem="there's no signing keychain at $keychain (make it once with scripts/make-signing-cert.sh)"; return; }
    # Anything that reads a locked keychain opens a password dialog, so look first, without one.
    if ! swift - "$keychain" 2>/dev/null <<'SWIFT'; then
import Security
var keychain: SecKeychain?
var status: SecKeychainStatus = 0
guard SecKeychainOpen(CommandLine.arguments[1], &keychain) == errSecSuccess,
      SecKeychainGetStatus(keychain, &status) == errSecSuccess else { exit(2) }
exit(status & UInt32(kSecUnlockStateStatus) != 0 ? 0 : 1)
SWIFT
        if [ -t 0 ]; then
            security unlock-keychain "$keychain" || { problem="the signing keychain is still locked"; return; }
        else
            problem="the signing keychain is locked; unlock it with: security unlock-keychain \"$keychain\""
            return
        fi
    fi
    found=$(security find-identity -p codesigning "$keychain" | sed -n 's/^ *[0-9]*) \([0-9A-Fa-f]\{40\}\) "sprig".*/\1/p' | sort -u)
    case $(printf '%s' "$found" | grep -c .) in
        0) problem="there's no identity named \"sprig\" in $keychain" ;;
        1) identity=$found ;;
        *) problem="$keychain has more than one identity named \"sprig\"" ;;
    esac
}

find_identity
if [ -n "$problem" ]; then
    echo "sign: can't sign ${app:-sprig} with sprig's certificate, because $problem." >&2
    exit 1
fi
[ -n "$app" ] || exit 0

sign() {
    output=$(codesign --force --sign "$identity" --keychain "$keychain" --timestamp=none --options runtime "$@" 2>&1) \
        || { echo "$output" >&2; exit 1; }
}
# Inside-out, without --deep: any nested frameworks and dylibs, then the app.
frameworks=$app/Contents/Frameworks
if [ -d "$frameworks" ]; then
    find "$frameworks" -depth \( -name '*.framework' -o -name '*.dylib' \) -print | while read -r code; do sign "$code"; done
fi
sign --preserve-metadata=entitlements "$app"
codesign --verify --strict --deep "$app" || { echo "sign: the signature of $app doesn't verify" >&2; exit 1; }
echo "signed with sprig's certificate $identity"
codesign -d -r- "$app" 2>/dev/null | sed -n 's/^designated => /designated requirement: /p'
