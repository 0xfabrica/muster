# Roadmap

What we build next, in order. Ideas often come from other products; we take the idea and write our
own design (see `docs/adr/0001-clean-room.md`): no names, copy, art or code from them.

Each item says what it is, why it matters, and the fence it needs: Muster's own actions that leave
the Mac wait for the person's yes in the chat, and a command in full access is the deliberate
exception (ADR 0006).

## Now

- **A notarized download**: once there is an Apple Developer account, releases go through
  `scripts/release.sh` with a Developer ID, so the first open has no warning.
- **Everything fluid, the rest**: scrolling the library and a room with four at work still to be
  sampled by hand; a working face costs about a tenth of a core, most of it waiting on the window
  server.

## Next

- **[Other apps on this Mac](specs/0004-other-apps.md)**: ask a teammate by voice to point
  out a control, preview an edit or make an approved change without leaving the current app.
  Start with read-only guidance. Keep each action behind its own card.

- **A teammate's own screen**: each teammate that needs a desktop gets a small virtual Mac of its
  own (a light VM on Apple's Virtualization framework, started on demand and stopped when idle),
  so it can use apps without touching the person's screen. Off unless the person switches it on,
  per teammate, like computer use; Settings says what it costs in memory and disk before it
  downloads anything. Its chat shows a live card of that
  screen with its status; clicking opens it large, and the person can take the mouse there (the
  hand-over rule of ADR 0025 still holds). The teammate's panel shows a small live view at the
  top. Why: today computer use borrows the person's own apps, one approval card per step; a screen
  of its own lets long browser work run unattended and stay visible. Fence: the VM is the
  sandbox; anything it sends out of the Mac still asks. Look first at small open-source VM
  managers for agents for how they boot and snapshot quickly; take the idea, not the code.

## Later

- **Muster on the iPhone**: the Mac stays the brain (keys, projects, commands, connectors); the
  phone is a remote for it: the crew, chats, calls, and approving cards, with a push when a
  teammate finishes or needs you. They talk through the person's own iCloud (CloudKit's private
  database and its pushes), so there is no server of ours. Waits on Xcode and a paid developer
  account; the Mac's side (publishing to iCloud, taking messages and answers back) can come first.
  Telegram and Slack already reach the crew from the phone today.

## How this list changes

New ideas go under Next or Later with one line on why. Something moves to Now when the item before
it ships. Finished items leave this list for [CHANGELOG.md](../CHANGELOG.md).
