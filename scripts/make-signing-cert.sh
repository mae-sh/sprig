#!/bin/sh
# Make sprig's code-signing certificate, once. Usage: scripts/make-signing-cert.sh
# On another Mac, put the backup back with: scripts/make-signing-cert.sh --restore FILE.p12
#
# A self-signed certificate valid for 25 years, with the code-signing extended key usage. Signed
# with it, sprig's designated requirement is its identifier and this certificate, not the hash of
# one build, so macOS keeps sprig's Accessibility permission through rebuilds. scripts/build.sh
# signs with it whenever it can (scripts/sign.sh).
#
# The identity goes into its own keychain file, locked with a password you choose. The login
# keychain, the default keychain and the keychain search list are never touched: every `security`
# call runs in a sandbox that can't change them. A .p12 backup is written as well.
#   SPRIG_SIGNING_KEYCHAIN   the keychain (default ~/Library/Keychains/sprig-signing.keychain-db)
#   SPRIG_SIGNING_P12        the backup (default ~/Desktop/sprig-signing.p12)
# The password is read from the terminal, or from standard input when that isn't a terminal.
set -eu

name="sprig"
keychain=${SPRIG_SIGNING_KEYCHAIN:-$HOME/Library/Keychains/sprig-signing.keychain-db}
p12=${SPRIG_SIGNING_P12:-$HOME/Desktop/sprig-signing.p12}

fail() { echo "make-signing-cert: $*" >&2; exit 1; }
# security(1), unable to write preferences (where the search list and the default keychain live)
# or the login keychain.
sec() {
    sandbox-exec -p "(version 1) (allow default)
        (deny mach-lookup (global-name \"com.apple.cfprefsd.agent\") (global-name \"com.apple.cfprefsd.daemon\"))
        (deny file-write* (subpath \"$HOME/Library/Preferences\") (literal \"$HOME/Library/Keychains/login.keychain-db\"))" \
        security "$@"
}

restore=
case ${1:-} in
    --restore) restore=${2:-}; [ -f "$restore" ] || fail "usage: scripts/make-signing-cert.sh --restore FILE.p12" ;;
    "") ;;
    *) fail "usage: scripts/make-signing-cert.sh [--restore FILE.p12]" ;;
esac
[ -e "$keychain" ] && fail "$keychain already exists. Nothing changed: sprig's Accessibility grant trusts the certificate in it."
[ -z "$restore" ] && [ -e "$p12" ] && fail "$p12 already exists. Nothing changed. Move it somewhere safe first if it's an old backup."

ask() {
    if [ -t 0 ]; then
        printf '%s' "$1" >&2
        stty -echo
        IFS= read -r answer || answer=
        stty echo
        echo >&2
    else
        IFS= read -r answer || answer=
    fi
}
if [ -n "$restore" ]; then
    ask "The backup's password: "
else
    ask "Password for the signing keychain and the .p12 (12+ characters, no \" or \\): "
fi
password=$answer
[ ${#password} -ge 12 ] || fail "the password needs at least 12 characters"
case $password in *\"* | *\\*) fail "the password can't contain \" or \\" ;; esac
if [ -t 0 ] && [ -z "$restore" ]; then
    ask "Again: "
    [ "$answer" = "$password" ] || fail "the passwords don't match"
fi
export SPRIG_SIGNING_PASSWORD="$password"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
if [ -n "$restore" ]; then
    cp "$restore" "$work/sprig.p12"
    openssl pkcs12 -in "$work/sprig.p12" -passin env:SPRIG_SIGNING_PASSWORD -nokeys -out "$work/cert.pem" 2>/dev/null \
        || fail "openssl can't open $restore with that password"
else
    printf '%s\n' "[req]" "distinguished_name = dn" "prompt = no" "x509_extensions = ext" \
        "[dn]" "CN = $name" \
        "[ext]" "basicConstraints = critical, CA:FALSE" "keyUsage = critical, digitalSignature" \
        "extendedKeyUsage = critical, codeSigning" "subjectKeyIdentifier = hash" >"$work/cert.cnf"
    # The private key is never on disk unencrypted.
    openssl req -x509 -newkey rsa:3072 -sha256 -days 9131 -config "$work/cert.cnf" \
        -keyout "$work/key.pem" -passout env:SPRIG_SIGNING_PASSWORD -out "$work/cert.pem" 2>/dev/null \
        || fail "openssl couldn't make the certificate"
    openssl pkcs12 -export -name "$name" -inkey "$work/key.pem" -passin env:SPRIG_SIGNING_PASSWORD \
        -in "$work/cert.pem" -passout env:SPRIG_SIGNING_PASSWORD -out "$work/sprig.p12" \
        || fail "openssl couldn't make the .p12"
fi
sha1=$(openssl x509 -in "$work/cert.pem" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')
expires=$(openssl x509 -in "$work/cert.pem" -noout -enddate | sed 's/.*=//')

# The commands go in through a pipe, so the password never shows in the process list. The
# keychain doesn't lock on a timer or on sleep, only at logout.
mkdir -p "$(dirname "$keychain")"
if ! printf '%s\n' \
    "create-keychain -p \"$password\" \"$keychain\"" \
    "set-keychain-settings \"$keychain\"" \
    "import \"$work/sprig.p12\" -k \"$keychain\" -f pkcs12 -P \"$password\" -T /usr/bin/codesign" \
    "set-key-partition-list -S apple-tool:,apple:,codesign: -s -k \"$password\" \"$keychain\"" \
    | sec -i >"$work/security.log" 2>&1 \
    || ! sec find-identity -p codesigning "$keychain" | grep -q "$sha1"; then
    rm -f "$keychain"
    fail "the keychain didn't take the identity, so nothing was kept: $(grep -i error "$work/security.log" | head -3)"
fi
cp /usr/bin/true "$work/probe"
if ! codesign --force --sign "$sha1" --keychain "$keychain" --timestamp=none "$work/probe" 2>"$work/codesign.log" \
    || ! codesign --verify --strict "$work/probe"; then
    rm -f "$keychain"
    fail "codesign can't sign with the new identity, so nothing was kept: $(cat "$work/codesign.log")"
fi

if [ -n "$restore" ]; then
    echo "Restored \"$name\" (SHA-1 $sha1, valid until $expires) into $keychain."
    echo "After each login, unlock it once before building: security unlock-keychain \"$keychain\""
    exit 0
fi
cp "$work/sprig.p12" "$p12"
chmod 600 "$p12"
cat <<EOF

Made "$name", valid until $expires.
  Keychain: $keychain
  SHA-1:    $sha1

1. Back up, together, in your password manager:
     - the file $p12
     - the password you just typed
   Then delete $p12. If the certificate is lost, a new one works too, but macOS forgets
   sprig's Accessibility permission once more.
2. After each login, unlock the keychain once before building (scripts/build.sh asks in a
   terminal; elsewhere builds stay ad-hoc until you do):
     security unlock-keychain "$keychain"
EOF
