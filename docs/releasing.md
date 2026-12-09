# Releasing Muster

`scripts/release.sh` builds a DMG for Apple silicon Macs on macOS 14 or later, in one of two kinds.

## Community build (no paid account)

```sh
VERSION=0.2.0 ./scripts/release.sh
```

It builds in release mode, signs the app with the project's own "Muster Development" identity
(made once by `scripts/dev-signing.sh`, kept in `~/Library/Developer/Muster`), verifies the
signature and packs `build/Muster-0.2.0.dmg` with a link to Applications. The last lines are the
DMG's SHA-256, for the release notes.

It is not notarized, so the first open needs the person's OK (README ▸ Get started says how).
Every release must be signed by the same identity: back up `~/Library/Developer/Muster`. A new
identity makes macOS treat an update as another app, so the Keychain asks again for every key.

## Developer ID build (paid Apple Developer account)

Opens with no warning: Developer ID signature, hardened runtime, notarized by Apple and stapled.

Once per Mac:

1. **A Developer ID certificate.** In Xcode, Settings ▸ Accounts ▸ Manage Certificates ▸ + ▸
   Developer ID Application; or create it at developer.apple.com/account/resources/certificates.
   Check it is there with `security find-identity -v -p codesigning`.
2. **Notary credentials in the Keychain.** Make an app-specific password at account.apple.com, then:

   ```sh
   xcrun notarytool store-credentials muster-notary \
     --apple-id you@example.com --team-id TEAMID --password abcd-efgh-ijkl-mnop
   ```

Each release:

```sh
VERSION=0.2.0 \
MUSTER_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
MUSTER_NOTARY_PROFILE=muster-notary \
./scripts/release.sh
```

Without `MUSTER_NOTARY_PROFILE` it stops after signing, to check locally. Moving from community
builds to Developer ID builds changes the signing identity once, so the Keychain asks once more.

## Before tagging

`./scripts/test-offline.sh` passes, snapshots look right in light and dark, and `CHANGELOG.md`
says what the release brings.

## Notes

- The build is for Apple silicon (`arm64`). An Intel build needs Xcode's build system for a
  universal binary.
- The bundle identifier is `app.muster.Muster`. Keep it: the Keychain items, the state file in
  `~/Library/Application Support/Muster` and macOS's permissions are tied to it and to the signing
  identity. Changing either makes macOS treat the release as another app.
- The state file is copied once a day into `Backups/` beside it (seven days kept). A file that does
  not read is set aside and the newest copy opens instead.
- Help ▸ Copy Diagnostics puts a report on the clipboard for a bug report: versions, teammates
  and connectors by name and state, and the latest problems. No keys, tokens or conversations.
  The same problems go to the system log under `app.muster.Muster`, with the message text private:
  `log show --predicate 'subsystem == "app.muster.Muster"' --last 1h`.
