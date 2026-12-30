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

Even so, macOS asks again after each rebuild that changes the code. Besides the certificate, a
Keychain item remembers which builds may read it, and for a certificate without an Apple team that
means the exact build (its `cdhash`): **Always Allow** covers that build only. Trusting the
certificate (`./scripts/trust-dev-cert.sh`) does not change this. So all keys and tokens live in
one item, `muster.keys` (ADR 0072), and a new build asks for that one, in one or two dialogs,
instead of once per key. What the vault holds keeps an item each and asks when it is used.

An "Apple Development" or Developer ID certificate (`MUSTER_SIGN_IDENTITY`) carries a team, which
should let the answer hold across builds; this has not been tried here.

To start over, delete `~/Library/Developer/Muster`. To sign with another certificate,
`MUSTER_SIGN_IDENTITY="Name" ./scripts/bundle.sh`. Releases need a Developer ID certificate and
notarization.

Anyone who can read your user folder could sign another app with this certificate and read Muster's
keys without a prompt. That is the trade for not being asked on every build; keep it to your own Mac.

Calendar, Reminders and Contacts use the same identity. The first time each is switched on, macOS
asks because of the usage strings in `scripts/bundle.sh`. An ad hoc signature would ask again after
every rebuild; "Muster Development" keeps the answer.
