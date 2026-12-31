# Long work runs as a job

Spec 0002, milestone 1. A teammate could only run a command that ended inside one tool call: at
most 600 seconds, and the teammate waited the whole time. A dev server never ends, a slow test suite
blocked the answer, and there was no way to read a build's output while it ran or to stop one thing
without stopping the teammate.

**`run_command` with `background` starts a job.** It is the same tool, so it gets the same approval
card, the same sandbox profile, and the same full-access exception (ADR 0006); there is no second
way in. The reply is one line with the job's id (`j-` and four hex digits). A denied card starts
nothing.

**One runner, two callers.** `CommandRunner.start` builds the process as `execute` always did
(profile, PATH, environment, one reader) and returns a `RunningCommand`. A foreground command is
start and wait, so both paths share every rule. A job writes its whole output to a file in
Muster's own spill folder, up to 50 MB, and keeps only the last 8 KB in memory for its card.

**The registry owns jobs, not approvals.** `JobRegistry` starts, reads, stops and lists them, and
says once when one ends. Caps: three running jobs per teammate, eight in the app, and two hours of
wall clock, after which the job is stopped and its card says why. A teammate sees only its own
jobs; another's id is answered as unknown.

**Reading waits instead of polling.** `job_output` returns the job's state, a slice and a byte
cursor; passing the cursor back as `since` reads only what came after. `wait_seconds` (up to 120)
holds the call until new output or the end. `job_kill` and `job_list` never ask: they read or stop
the teammate's own work, and the card shows a stop.

**An end is told, never acted on.** When a job ends during the teammate's answer, the next step
carries a harness line naming it, unless the teammate already read the end. Outside an answer the
chat gets one quiet line. No answer is started for a job; routines are what the person asked for.

**Nothing outlives Muster.** A process started by `Process` leads its own process group, so a stop
signals the group: SIGTERM, then SIGKILL two seconds later, and children go with it. Stopping a
teammate stops its jobs; quitting stops all of them before the app exits. Jobs are not saved: a
card left running at launch reads "Interrupted when Muster quit.", like any step cut off by quitting.

**What the person sees.** A running job's card says "Running in the background" with a live clock
and Stop; an ended one says "Finished · exit 0", "Stopped by you" or the limit, with its last lines.
The teammate's panel has a Jobs section, running first, with Stop and Clear. `nowDoing` ignores
jobs: one runs beside the answer, not as its step.

The cost is a few files in the spill folder (cleaned after a week, like other saved output) and a
job's output capped at 50 MB, with a line saying where it stopped.

**Only on this Mac (2026-12-30).** A job is a process Muster started and can signal. In a remote
workspace `background` is refused, and pointing a teammate somewhere else stops the jobs it had here
(ADR 0075).

**On a server a job belongs to its workspace (2026-12-30).** There it is a step that starts a process in the workspace's container,
so it outlives the server and is found again by its id (ADR 0078). It is still approved, three at most, two hours at most,
and its end is told and starts no answer. On a Mac nothing changes: nothing outlives Muster, and a remote workspace has no jobs.
