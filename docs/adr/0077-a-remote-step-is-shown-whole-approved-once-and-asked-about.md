# A remote step is shown whole, approved once and asked about

ADR 0075 says where a step acts and ADR 0076 how Muster gets there. With this, a teammate works there: it
lists, finds, searches, reads, writes, edits, reads git and runs commands in a remote workspace, one
approved step at a time. The conversation and the answer stay on this Mac.

**The person connects.** Muster never connects by itself, not at launch and not because a teammate asks. A
connection is open for one workspace as it is set up now, and for one run of the process on the other side
(its *boot*). Disconnecting, a change to the way in, a restart over there or a lost line closes it, and nothing
runs until the person connects again. So does connecting again: the one before ends first, with every card that
waited for it, so a second try that fails leaves no way in. There is one attempt at a time, and one that ends after
it was given up opens nothing.

**What the card shows is all there is.** A step is worked out before anyone is asked: the place, the
command or path, and for a file the whole diff. Characters that cannot be seen or that reorder the text
are written out. So is every value it is sent with, after limits and defaults: the folder, the filter, what a search
brings, the git reference, the most it returns, how long a command may take. What the teammate wrote is in quotes;
what is not is Muster's own words. The card and the request are made from one version of the step, already trimmed and
within its limits, and the workspace takes it to the letter, so neither can say something the other does not. The reason it gives is shown as its words and settles nothing. A change too long to show whole is not asked; the teammate has to split it. A yes
counts only on the card itself. The island, the menu bar, the palette and the shortcut cannot show all of it, so there
the button says Review and opens the chat. A no counts anywhere.

**One yes, one step, one place, ten minutes.** The approval belongs to the step's id, the teammate, the
workspace at that revision, the fingerprint and the boot. All of it is checked again after the yes. It
does not outlive a quit: a card that waited says it did not run, and the teammate has to ask again. This is
stricter than ADR 0064, because the connection it was approved for is gone.

**A file changes from the version that was read.** The teammate reads first. The change is made on this Mac from
that text, shown against it, and sent with its hash. If the file is another by then, the workspace
refuses. A file nobody read can only be created, not replaced. What was read is known to the teammate that read it, on
that connection: it is forgotten when the workspace changes hands. Two texts are the same only byte by byte, and
whether the last line ends is a mark of its own in the diff, not words in it.

**A step is taken once.** The workspace keeps every step's id before doing it. The same id again is refused,
even as something else. When an answer is lost, Muster asks what became of the step and never sends it
again:

| What the workspace says | What Muster does |
|---|---|
| It ended | The card and the teammate get the answer, as if it had not been lost |
| It ended, and not how | Still in doubt. What a whole answer has to say is kept with the card, so one that comes after a relaunch is held to the same as one that comes at once |
| It never came | It did not run, and asking called it off, so it will not if it comes late |
| It is still running | Asks again for a while |
| Nobody answers | The card says it may have run and keeps the way to ask. The teammate is told not to repeat it. Connecting asks first |
| It started again since | It cannot be known. The card says so |

That it is about to be sent is on disk before it leaves, so a quit in the middle ends the same way.

**Stopping is asked for, not declared.** Hanging up makes the workspace end the command. The card says that it was
asked to stop until the workspace says that it did.

**Restore is a step too.** Both texts are kept on this Mac. Putting a file back shows its diff, needs a yes,
and is refused if the file changed since. A file the step created is removed.

**What stops when Muster closes.** Everything there. Quitting hangs up, which ends the command that was
running. There are no background commands, and routines run only while Muster is open. Work that goes on without
this Mac is for Muster Server.

## Limits

- The workspace's memory of its steps ends with its process. After a restart the honest answer is that
  nobody knows. Writing it on the workspace's disk would let its own commands change it.
- A command the person approves can do anything in its workspace, including to what other steps left.
- A step is approved by what it says, not by what it does: `make test` runs whatever the Makefile says.
- What a card showed is kept with the conversation on this Mac, diffs of remote files included, and Restore keeps
  both texts with the other checkpoints. A step found out about after a reconnection has no Restore.
- Every step asks, reads included. That is slow on purpose, for the first version.

**On a server (2026-12-30)** the same steps go over a socket to the workspace beside it. A card outlives a restart, waits 24 hours, and
reads can go without one if the owner says so. The rest of this decision holds there (ADR 0078).
