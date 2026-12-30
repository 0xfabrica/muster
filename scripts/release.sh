#!/bin/sh
# Builds a Muster release DMG. Two kinds, chosen by MUSTER_SIGN_IDENTITY:
#
#   VERSION=0.2.0 ./scripts/release.sh
#     Community build: signed with the project's own "Muster Development" identity (stable across
#     releases, so the Keychain keeps "Always Allow" after an update) but not notarized. macOS asks
#     the person to confirm the first open; README ▸ Get started says how.
#
#   VERSION=0.2.0 \
#   MUSTER_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
#   MUSTER_NOTARY_PROFILE=muster-notary \
#   ./scripts/release.sh
#     Developer ID build: hardened runtime, notarized by Apple and stapled, opens with no warning.
#     Needs a paid Apple Developer account. Leave MUSTER_NOTARY_PROFILE out to stop after signing.
#
# See docs/releasing.md.
set -eu
cd "$(dirname "$0")/.."

: "${VERSION:?Set VERSION, for example VERSION=0.2.0}"
developer_id=false
case "${MUSTER_SIGN_IDENTITY:-}" in
  "") ;;
  "Developer ID Application:"*) developer_id=true ;;
  *) echo "MUSTER_SIGN_IDENTITY must be a \"Developer ID Application: …\" certificate, or unset for a community build." >&2; exit 1 ;;
esac

app=build/Muster.app
dmg="build/Muster-$VERSION.dmg"

echo "Building ${VERSION}…"
# Without a Developer ID, bundle.sh signs with "Muster Development" (scripts/dev-signing.sh).
# Keep ~/Library/Developer/Muster backed up: a new identity makes macOS treat an update as
# another app and ask for every Keychain item again.
MUSTER_SIGN_IDENTITY="" CONFIG=release VERSION="$VERSION" ./scripts/bundle.sh

if $developer_id; then
  echo "Signing with the hardened runtime…"
  # bundle.sh signed it already; this signature adds the runtime and a secure timestamp, which
  # notarization requires.
  # The hardened runtime blocks the microphone unless the app says it uses it (calls, ADR 0042).
  codesign --force --options runtime --timestamp --entitlements Resources/Muster.entitlements --sign "$MUSTER_SIGN_IDENTITY" "$app"
fi
codesign --verify --deep --strict --verbose=2 "$app"

echo "Packing ${dmg}…"
staging=$(mktemp -d)
trap 'rm -rf "$staging"' EXIT
cp -R "$app" "$staging/"
ln -s /Applications "$staging/Applications"
rm -f "$dmg"
hdiutil create -volname "Muster $VERSION" -srcfolder "$staging" -fs HFS+ -format UDZO "$dmg" >/dev/null

if ! $developer_id; then
  shasum -a 256 "$dmg"
  echo "Community build ready: $dmg (not notarized; the first open needs the person's OK)."
  exit 0
fi

codesign --force --timestamp --sign "$MUSTER_SIGN_IDENTITY" "$dmg"

if [ -z "${MUSTER_NOTARY_PROFILE:-}" ]; then
  echo "Signed $dmg. Set MUSTER_NOTARY_PROFILE to notarize it before sharing."
  exit 0
fi

echo "Notarizing (this takes a few minutes)…"
xcrun notarytool submit "$dmg" --keychain-profile "$MUSTER_NOTARY_PROFILE" --wait
xcrun stapler staple "$dmg"
spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
shasum -a 256 "$dmg"
echo "Ready to share: $dmg"
