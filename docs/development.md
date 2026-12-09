# Developing Muster

## Keychain prompts and signing

Muster keeps keys in the Keychain, and macOS lets an app read its items without asking only when
the app keeps the same identity. An ad hoc signature changes with every build, so each build looked
like a new app and asked again for every saved key.

`scripts/bundle.sh` (and `scripts/dev.sh`, which calls it) now signs every build with one
certificate, "Muster Development". The first build makes it with `scripts/dev-signing.sh`, in a
keychain of its own at `~/Library/Developer/Muster/Signing.keychain-db` with a random password
beside it. That keychain is added to the search list only while `codesign` runs, and the
certificate is not trusted system-wide: it only gives builds a stable identity.

The first build asks for the Keychain password when Muster reads a saved key; enter it and choose
**Always Allow**, and later builds do not ask. (An existing Muster whose Keychain items name an older
ad hoc build asks once more after the switch.)

If macOS still asks for your password after every rebuild, the local `"Muster Development"`
certificate is still marked untrusted (`CSSMERR_TP_NOT_TRUSTED`) and `securityd` will not honor
**Always Allow** across new binaries. Run `./scripts/trust-dev-cert.sh` once to trust `"Muster
Development"` for **Code Signing only** (`-p codeSign`) in your login keychain (or pass an Apple
Development / Developer ID certificate via `MUSTER_SIGN_IDENTITY`).

To start over, delete `~/Library/Developer/Muster`. To sign with another certificate,
`MUSTER_SIGN_IDENTITY="Name" ./scripts/bundle.sh`. Releases need a Developer ID certificate and
notarization.

Anyone who can read your user folder could sign another app with this certificate and read Muster's
keys without a prompt. That is the trade for not being asked on every build; keep it to your own Mac.

Calendar, Reminders and Contacts use the same identity. The first time each is switched on, macOS
asks because of the usage strings in `scripts/bundle.sh`. An ad hoc signature would ask again after
every rebuild; "Muster Development" keeps the answer.
