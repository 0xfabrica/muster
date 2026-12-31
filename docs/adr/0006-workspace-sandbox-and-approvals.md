# A folder per teammate, a sandbox for commands, and a yes before anything reaches out

Teammates do real work with five tools: `list_files`, `read_file`, `write_file`, `run_command` and
`read_web`. Each tool has its own fence:

- **Files.** File tools work only inside the teammate's folder (`Workspaces/<id>` next to
  `state.json`). Paths are resolved through symlinks, including for files that do not exist yet,
  and anything that lands outside is rejected. Files need no approval: the folder is the
  teammate's own.
- **Commands.** Commands run under `sandbox-exec` with a profile that allows reading and network but
  denies writing anywhere except the folder and temporary directories, 60 seconds by default and up
  to 600. Every command waits for the person's Run or Deny, unless the teammate is in full access
  (below).
- **Web.** `read_web` asks too, unless the person marks that teammate as trusted for the web, since
  a URL can carry data out.

**Full access.** It is the one mode that drops both fences at once: no approval card and no
`sandbox-exec` profile, so commands run with the Mac's own permissions and can change anything the
person can. It is chosen per teammate and shows in the chat. It exists because a sandbox cannot
nest: a harness that opens its own profile — SwiftPM's manifest sandbox is the usual case — dies
inside Muster's, so a teammate in full access is the only reliable way to build or test such a
project from Muster. Ask first and Auto keep the card and the profile. Muster's own sending, posting,
drafts, computer-use steps and vault fills still ask; a raw command in full access is the deliberate
exception, and so are its connectors.

**Connectors in full access (2026-12-22).** The teammate's own connectors run without a card, reads
and changes alike. They used to ask, which protected little: the same teammate could already run
`gh` or `curl` with no card, so the person only got a prompt for every read. Two things still ask: a
tool its server marks as destructive, and a connector lent for one message, which is not the
teammate's. The calls stay in the chat as lines that open.

**When Muster already runs inside a sandbox.** macOS does not nest seatbelt profiles. A process that
is already sandboxed cannot apply another one, so every child that opens its own — SwiftPM's manifest
sandbox is the usual case — dies with `sandbox_apply: Operation not permitted` (exit 71) and reports
an invalid manifest. The runner probes once, at first use, with the same shape of profile a command
gets, and then: applies it when it can; runs commands without Muster's wrapper when this process is
already inside another sandbox (that one stays the fence); and refuses a fenced command with an
explanation when `sandbox-exec` is missing or would not start, rather than running it unfenced. If
that outer sandbox is permissive, commands run with its permissions: Muster cannot build a fence out
of a profile it is not allowed to apply. The profile is unchanged whenever Muster runs on its own,
and full access never uses the wrapper.

**Why not an app-wide sandbox.** We considered turning on the App Sandbox for the whole app. It
would also block the user's own legitimate setups (Homebrew tools, their files when asked), and the
per-command profile already gives the property that matters: a model cannot change anything
outside its folder without the person seeing the exact command first. That is why full access is a
deliberate choice per teammate, never the default.

**Only on this Mac (2026-12-30).** Everything above is about a teammate that works here. In a remote
workspace neither full access nor web trust counts: every step asks, reads included, and a teammate
that moves loses both (ADR 0075). The fence there is the remote environment's, not this profile.

**Pausing and stopping.** An approval pauses the teammate's turn on a continuation. Stopping the
teammate answers no. Cards still waiting or running when the app quits are marked interrupted at
the next launch.
