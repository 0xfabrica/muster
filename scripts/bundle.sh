#!/bin/sh
# Builds build/Muster.app from the Swift package. No Xcode needed.
# Signed with one stable identity (see below); scripts/release.sh packs it for other Macs.
set -eu
cd "$(dirname "$0")/.."

version=${VERSION:-0.1.0}
case "$version" in
  *[!0-9.]* | *..* | .* | *.) echo "VERSION must look like 0.2.0 (got: $version)." >&2; exit 1 ;;
esac
# CONFIG=debug builds faster; scripts/dev.sh uses it.
config=${CONFIG:-release}
# Set MUSTER_PERSONAL_CLI_BRAINS=1 for a personal local build that includes Claude Code, Codex & Gemini plan (Antigravity) CLIs.
extra_flags=""
if [ "${MUSTER_PERSONAL_CLI_BRAINS:-0}" = "1" ]; then
  extra_flags="-Xswiftc -DMUSTER_PERSONAL_CLI_BRAINS"
fi
# shellcheck disable=SC2086
swift build -c "$config" --arch arm64 $extra_flags

app=build/Muster.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
# shellcheck disable=SC2086
cp "$(swift build -c "$config" --arch arm64 $extra_flags --show-bin-path)/Muster" "$app/Contents/MacOS/Muster"
# The app icon (see Resources/README.md).
if [ -f Resources/AppIcon.icns ]; then
  cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
fi

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Muster</string>
  <key>CFBundleDisplayName</key><string>Muster</string>
  <key>CFBundleIdentifier</key><string>app.muster.Muster</string>
  <key>CFBundleExecutable</key><string>Muster</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSCalendarsFullAccessUsageDescription</key>
  <string>Muster reads your calendars and adds events you approve in the chat.</string>
  <key>NSRemindersFullAccessUsageDescription</key>
  <string>Muster reads your reminders and adds ones you approve in the chat.</string>
  <key>NSContactsUsageDescription</key>
  <string>Muster looks up names, emails and phone numbers when you ask a teammate.</string>
  <key>NSMicrophoneUsageDescription</key>
  <string>Muster listens while you talk with a teammate in a call, and only then.</string>
  <key>NSSpeechRecognitionUsageDescription</key>
  <string>Muster turns what you say in a call into the message your teammate reads, on this Mac when it can.</string>
  <key>NSCameraUsageDescription</key>
  <string>Muster uses the camera only while you turn on Camera in a Full Live session, in memory only and never saved.</string>
  <key>NSScreenCaptureUsageDescription</key>
  <string>Muster reads your screen only when you allow a teammate to look or turn on Full Live screen streaming.</string>
  <key>NSAppTransportSecurity</key>
  <dict>
    <!-- Ollama and other local models answer on plain http://localhost -->
    <key>NSAllowsLocalNetworking</key><true/>
  </dict>
</dict>
</plist>
PLIST

# Sign with one stable identity, so macOS sees every build as the same app and "Always Allow" on
# the Keychain sticks; an ad hoc signature changes each build and asks again. MUSTER_SIGN_IDENTITY
# picks a certificate; otherwise scripts/dev-signing.sh makes "Muster Development" once, in a
# keychain of its own (see docs/development.md).
if [ -n "${MUSTER_SIGN_IDENTITY:-}" ]; then
  codesign --force --sign "$MUSTER_SIGN_IDENTITY" "$app"
elif ./scripts/dev-signing.sh; then
  keychain="$HOME/Library/Developer/Muster/Signing.keychain-db"
  security unlock-keychain -p "$(cat "$HOME/Library/Developer/Muster/Signing.password")" "$keychain"
  # codesign only looks in the search list: add the signing keychain for this one command.
  searchlist=$(security list-keychains -d user | sed 's/^ *"//; s/"$//')
  restore() {
    # shellcheck disable=SC2086
    security list-keychains -d user -s $searchlist
  }
  trap restore EXIT
  # shellcheck disable=SC2086
  security list-keychains -d user -s $searchlist "$keychain"
  codesign --force --sign "Muster Development" "$app"
  restore
  trap - EXIT
else
  codesign --force --sign - "$app"
fi
echo "Built $app"
