# A routine's first runs only say what they would do

Idea taken from a published research prototype of a proactive coding agent (MIT;
github.com/deepseek-ai/dsh-superagent-prototype): a scheduled task that acts in the world starts in
rehearsal mode until the person sees its first runs are right. Restated for Muster's routines
(ADR 0008); nothing of its code is used.

Routines run while nobody is watching. When a routine drafts emails, edits files, or runs commands,
the cheapest moment to catch a wrong instruction is before it touches anything.

**New or imported action routines start in dry run.** `Routine.looksLikeItActs(_:)` checks whether
the instructions ask to draft, send, edit, write, create, delete, post, commit, push, deploy, run,
or schedule. When true, the routine starts with `dryRun = true`. Read-only routines (summaries,
checks, morning briefs) start active as before, and existing routines in saved `state.json` files
decode with `dryRun = false`.

**Enforced at the harness level.** While a dry-run routine executes, `respond` filters the offered
tools strictly to read-only (`mayRunInParallel`) tools and omits deferred write tools. The routine
can still read files, git, mail, Calendar, and read-only connectors to gather real facts, then
prints a concise list of what it *would* have done — without ever mutating state or stalling on an
approval card.

**One-click graduation.** Both the routine row in `RoutinesSheet` and the run marker in the chat
show a `Dry run` badge alongside a **Let it act** button (`promoteRoutineFromDryRun(_:)`) that
flips `dryRun` off once the person trusts it.
