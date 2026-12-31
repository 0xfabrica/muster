# The destination travels with every step

Teammates will work on a machine of the person's over SSH. The danger is not the connection: it is a
step meant for that machine that runs on this Mac, or a yes given for one place that is spent in
another. This decision comes first, before anything connects, and settles where a step acts.

**A teammate has a destination.** `Agent.destination` is this Mac or a remote workspace, saved as
the workspace's id, its root and its revision. It says where tools act. Where the answer itself
runs is a separate question, and for now the answer always runs on this Mac. A Daytona cloud computer
is not a destination: it stays a tool of its own (ADR 0051).

**Unknown is never local.** A file from before destinations opens on this Mac, because that is where
those teammates worked. Any other value Muster cannot read is kept as it is and blocks the
teammate. So does a workspace that was removed, that moved since it was chosen (its revision goes
up), or that is not connected. Each says what happened. None falls back to the Mac.

**A remote workspace has one teammate.** Pointing a second one at it is refused. A copy of a teammate that works in
one starts with its place *undecided*, which is not this Mac either: nothing runs until the person chooses. If a
file from before says that two share one, neither runs anything there until the person moves one.

**There is no local folder that stands for a remote one.** `localWorkspace(for:)` returns nil for a
teammate that works elsewhere, and so does `projectURL`, so the compiler asks every caller what to do. A
remote path is a string, never a file URL, and is not turned into a link, a preview or an "Open".

**One interface runs files, git and commands.** A `WorkspaceExecutor` takes a `WorkspaceOperation`
and is made for one destination. The local one is the folder with the fences of ADR 0006. The remote
one is a `RemoteSession`, open only while the person has the workspace connected (ADR 0077).

**Away from this Mac, a list says what may run.** `DestinationPolicy.remoteTools` holds the eight
tools an executor carries out. Everything else is refused, including tools added later, and whatever the
model names. The check comes first in `performTool`, before what was offered, connectors, modes
and cards. `docs/destinations.md` has every tool with its decision, and a test compares it with the
code.

**What else could act here is closed too.** In a remote workspace a teammate has:

- a brain Muster calls over its API. A coding tool on this Mac (Claude Code, Codex, OpenCode, Gemini
  plan) brings its own hands, so it is refused, as the main brain and as the backup;
- no connectors, not even one lent for a message, and nothing over the MCP bridge;
- no Live, Drive, push to talk or other apps;
- no attachments from this Mac;
- no handoffs, in either direction, and no turn in a room. A remote teammate must not get work done
  here through another one. The other direction is closed as well, because the reply would carry words from that
  machine to a teammate that may act here without asking.

**Every step there asks,** reads included. Full access and web trust are about this Mac and count for
nothing in a remote workspace. Moving a teammate, in either direction, also turns them off: by the
time it comes back, its conversation holds text from another machine. A brain that only works in full
access keeps it (ADR 0034).

**An answer acts where it started.** `AnswerScope` carries the destination, so an answer whose
teammate moved can do nothing more. `setDestination` stops the answer, its jobs and its handoffs, and
answers no to its waiting cards. The destination is checked again after the yes, just before the step
is sent. A card saved across a quit keeps its destination, and its yes does not count anywhere else
(ADR 0064). On this Mac it also keeps the folder, by its real path: a command approved for one project
does not run in another after a relaunch.

**An old copy cannot give back what was taken.** Editors save a whole teammate, which may have been
copied before it moved. Saving never moves it, and a copy from before the last move or change of
access may take full access or web trust away but not turn them on. `accessRevision` tells such a copy
apart even when the teammate has come back to where it was.

**A refusal answers what waited.** Whoever runs a teammate calls `respond` again while messages wait.
Every way out before a brain is asked goes through `refuse`, which empties that queue; a blocked
destination would otherwise be reported for ever.

## What this costs

- A remote teammate is alone and slow to approve. Rooms, handoffs and the harmless tools (plan,
  memory, tables) can come back one by one, each with its row and its test.
- Long output is cut without a saved copy: `read_output` reads files on this Mac.
- A copy of a teammate points at the same workspace. One workspace per teammate is for the
  connection to enforce.

## Going back

An older Muster ignores `destination` and `remoteWorkspaces`, treats every teammate as local, and
drops both fields when it saves. Before opening the state with an older version, point
every teammate back at this Mac, or restore a backup from before.
