# Computer use looks first, through a tool the person installs

Teammates can now read other apps on the Mac. They use `agent-desktop` (Vercel Labs, Apache-2.0),
a command-line tool that walks an app's accessibility tree and prints JSON. Muster does not ship
it: the person installs it with `npm install -g agent-desktop`, and Muster looks for it on the
PATH and in the usual install folders, since an app opened from the Finder has a short PATH.

**Off until switched on**, in Settings ▸ Mac apps ▸ Other apps. The row says what is missing: the
tool, or the Accessibility permission. The tool is a child of Muster, so macOS asks about Muster;
the stable "Muster Development" signature keeps that yes across rebuilds.

**Looking only, in this first step.** Two tools: `list_open_apps`, free, which names the open
apps; and `look_at_app`, which shows a card with Allow or Deny before reading an app's front
window. A yes covers that app for the rest of the answer, so a teammate that looks twice does
not ask twice; the next answer asks again. The window comes back as an indented outline of roles,
names and values, at most 12,000 characters, without the tool's element refs: nothing can act on
them yet.

**Acting comes next, one card per step.** A click or a typed text will each be a card with Run or
Deny, like a command (ADR 0006), and will take a fresh look first, since refs belong to the
snapshot that made them. Physical input (`--headed`) stays off.

**Not run under the workspace sandbox.** Reading another app's accessibility tree is exactly what
the sandbox profile forbids, so the fence here is the switch, the permission and the card, not
`sandbox-exec`.

**Update: Muster fetches the tool when asked.** The row offers Install once the switch is on.
Muster downloads one pinned version of the npm package Vercel Labs publishes, checks it against a
pinned SHA-256, and keeps only the native binary and its macOS helper in
`~/Library/Application Support/Muster/Tools`, searched before the PATH. No Node and no Terminal;
a new version is a new pin in `DesktopInstaller`. An npm install still works.

**Amendment ([ADR 0058](0058-other-apps-sessions-modes-and-native-migration.md)).** Backend
availability is now separated from `agent-desktop`'s CLI path (`toolURL()`). External CLI
installation remains required only for the legacy `AgentDesktop` adapter, which is preserved for
rollback, while native Accessibility backends report availability and Accessibility permission
directly without requiring a downloaded CLI.
