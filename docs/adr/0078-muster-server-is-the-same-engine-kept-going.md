# Muster Server is the same engine, kept going

A teammate on a Mac works while the Mac is on. The person wants to give it work, close the Mac, and find it done or
waiting for a yes. ADR 0008 and 0038 ruled that out because a runner without a window would need the keys, the state
and somewhere to approve, all of them again. A server on a Linux machine of the person's has all three of its own.

**One engine.** `MusterCore` compiles on Linux and `muster-server` runs `AppModel`: the same answer loop, tools, checks
before a step, retries, compaction and saving. There is no second loop. `EngineHost` says where it runs, and what
differs is in `Sources/MusterCore/Server`. What needs an Apple framework is behind `#if os(macOS)`; elsewhere
`Linux/Adapters.swift` says no, as macOS does when it does not allow something. SwiftUI, AppKit, the Keychain and
capture are not in the program.

**It runs nothing on itself.** Every teammate on a server works in a workspace (ADR 0075), in the container of ADR
0076: another user, no network, and nothing shared but a socket. It is reached over that socket instead of SSH, with the
same protocol, so a step is still shown whole, approved, taken once and asked about (ADR 0077). A teammate with no
workspace is refused before a brain is asked. `docs/destinations.md` says which tools are there.

**What was promised is on disk first.** A message is saved before it is accepted, a card before it can be answered, an
answer before it counts, a step before it is sent, and the end of the work before it is told. State, runs, waiting steps
and events are one file, replaced whole and synced, so they never disagree. What cannot be written down did not happen: a
message is refused and is nowhere, a card is still waiting, and nothing is sent. Only Stop goes ahead, and says that it was not saved.

**After a restart it finds out before it goes on.**

| How it was cut off | What it does |
|---|---|
| A card was waiting | The same card waits. The step itself was saved, so a yes does exactly what was shown, and the brain is not asked to say it again |
| The yes was given and nothing was sent | It did not run. The card says so, and the teammate asks again |
| A step had been sent | It asks the workspace. When that is known it goes on, with the result |
| The workspace started again too | Nobody can know. The teammate is blocked until its owner says |
| It keeps being cut off | After five times it is blocked: it may be what ends the server |
| Its owner had stopped it | It stays stopped |

**The same holds while it stays on.** When the answer to a step is lost, the teammate does nothing more, not even what it had
asked for in the same breath, until the workspace says what became of it. Then the work goes on, or is blocked. The brain is not told to
be careful and trusted with it. The server looks at each workspace every few seconds, so one that started again is noticed
with nothing going on there. One that only could not be reached is the same one when it is back.

**What it knows of a step is not in the conversation.** A step that changes something is noted by its id in `ServerRecord.steps`, in the
write that sends it, and leaves when it is known how it ended. Whether a teammate may go on is decided by that list alone: a long
conversation, one that was cut down, or a card that is gone change nothing. One step left is enough to stop it.

**What became of a step reaches the teammate that asked for it.** The change that settles a step writes a report of it
(`ServerRecord.reports`): its id, the tool, whether it was done, went wrong, was refused, never ran or was denied, its exit code and
its output, shortened to 4,000 characters and with no key in it. A brain gets it as that tool's result, which is what it is: words from a
workspace. It is told when the conversation does not show the step's card, because it is gone or out of the 40 messages a brain is shown,
and always when it was found out later. It stays until a brain has answered with it in front and the work is over, so
another restart, at any point, starts from it again. If nothing says what a step was, its teammate cannot be told, and is blocked. That
a job ended is kept the same way.

**A block is the owner's to lift.** `ServerRecord.blocks` holds a teammate, not a run, so it outlives the run, the history and the
server. While it is there nothing starts by itself: a routine that falls due keeps its place, and one run makes up for all it missed.
Writing to the teammate lifts it, once that is on disk, and so does `unblock`, which gives it no work. What was written before the owner
was told does not count, nor do Stop, `resume`, or a change to a routine. Other teammates go on.

**A yes lasts longer.** On a Mac it is for one connection and ten minutes. Here the step is saved, a change is for the
version of the file that was read, and the owner may be asleep: a card waits 24 hours, or what the configuration says.
It is still for one step in one place, and answering it twice, or from ten clients at once, counts once.

**Reads can go without a card, when the owner says so.** `"reads": "free"` for a teammate, in the configuration, which no
model and no workspace can touch. It is for its own workspace, which has no network. What changes something always asks.

**Jobs belong to the workspace.** A command approved with `background` goes on there for up to two hours. It is a step, so
it starts once, and its id is the step's. The server writes it down before sending it, finds it after a restart, and
says that it was lost if the workspace started again. Stop is kept with the job and asked for until the workspace says how it
ended, through an outage and a restart; until then the job is running and *stopping*, and one that had ended by itself says so. This changes ADR 0038 for a server only.

**A routine has one place that runs it.** `Routine.owner` names a server, or is nil for a Mac. Each runs only its own, also
when the same routine is in two files. One that was due while the server was down runs once. A rehearsal that is cut off
goes on as a rehearsal. This changes ADR 0008.

**A copy is another server.** Restoring one ends what it had going, takes back its waiting cards, turns its routines off, gives
it a new id and holds it until the owner says `resume`. The server it was copied from may have gone on. An older server
does not open the data of a newer one, and no server opens a Mac's.

**Its secrets are files its owner puts there,** readable by its user alone. It writes none, takes none from a Mac, and they
are in no state, log, event or copy. A key that a provider quotes in an error is redacted before it is kept. A provider
cannot redirect a request, which carries the key, somewhere else.

**It listens on no port.** Its owner speaks to it through a socket that only its user can open, from the machine itself.
Paired clients on other machines, with a protocol of their own, are the next step.

## Not on a server yet

Handoffs, rooms, connectors, memories, web reading, skills, chat apps, pictures, Restore and routines a teammate sets for
itself. They are refused by the list of ADR 0075, not only left out of what is offered.

## What it costs

- The engine's macOS code stays in the same target behind `#if`. Splitting it would touch every file of the core for
  no gain in what the server can reach: Linux does not compile it.
- After a restart the brain reads its earlier steps from the cards, with their output cut to 2,000 characters, or from the reports of its
  open work, cut to 4,000. What it only read has to be read again.
- The state is one file written whole. It is right for one owner, not for many.
- An answer that was being written when the server ended is asked for again, and paid for again.
- A workspace is trusted to say what became of a step, as in ADR 0077. It cannot widen what a teammate may do.
