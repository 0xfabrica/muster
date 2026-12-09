#!/bin/sh
# Trusts the local "Muster Development" certificate for Code Signing ONLY in your login keychain.
#
# Why: macOS Keychain checks whether the app's code-signing certificate is trusted before honoring
# "Always Allow" across rebuilds. An untrusted self-signed cert (CSSMERR_TP_NOT_TRUSTED) causes
# macOS to ask for your Mac password on every rebuild of build/Muster.app.
#
# Scope: `-p codeSign` in your user login keychain only (never SSL/TLS, never system-wide).
# Run once; macOS will ask you to approve the trust setting once, then "Always Allow" sticks.
set -eu
cd "$(dirname "$0")/.."

./scripts/dev-signing.sh

dir="$HOME/Library/Developer/Muster"
keychain="$dir/Signing.keychain-db"
password_file="$dir/Signing.password"
name="Muster Development"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

security unlock-keychain -p "$(cat "$password_file")" "$keychain"
security find-certificate -c "$name" -p "$keychain" > "$work/cert.pem"
/usr/bin/openssl x509 -in "$work/cert.pem" -outform der -out "$work/cert.cer"

echo "Adding Code Signing trust for \"$name\" to your login keychain (macOS will ask once)..."
security add-trusted-cert -r trustRoot -p codeSign -k "$HOME/Library/Keychains/login.keychain-db" "$work/cert.cer"

echo "Done. Verifying code-signing trust:"
security find-identity -v -p codesigning "$keychain"
echo "Rebuild with ./scripts/bundle.sh and click 'Always Allow' once — later builds will not ask again."
