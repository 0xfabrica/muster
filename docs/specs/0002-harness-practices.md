# A harness that runs long work and keeps its context honest

Written with the `to-spec` skill and kept here as the design record. It distils the architecture
and working practices of a mature coding-agent harness into what Muster's own harness needs next.

**For the implementing agent:** read `AGENTS.md` first, then `docs/adr/0006` (the fence),
`docs/adr/0033` (the harness) and `docs/adr/0014` (turns and hiccups). This spec is the decision
record: implement it in the order of the milestones, do not re-open its product decisions, and keep
the clean-room rule — behaviours and architecture are the reference, never their code, prompts or
wording. A milestone is done when the definition of done at the end of this file holds for it.

## Problem Statement

Muster's harness is careful about approvals and verification, but it is still a harness that only
works one step at a time:

- A teammate can only run a command that finishes inside one tool call. A dev server, a long build
  or a slow test suite either does not fit in the 600 second timeout or blocks the teammate for the
  whole time; there is no way to keep it running, read its output, talk to it, or stop it.
- Context is managed by reacting: Muster only compacts after a provider says the prompt was too
  long, once, and the step that failed is lost. Long sessions pay for a failed request and a person
  sees an error before the harness catches up.
- Every tool schema is sent on every request, so a teammate that can use connectors, Mac apps,
  computer use, the vault and data cards spends a large part of every prompt on tools it will not
  touch this step. That is paid twice: money and the room left for the conversation.
- File edits cannot be undone. A wrong edit is visible as a diff but the person has to fix it by
  hand or dig in git; there is no "put this file back the way it was before that step".
- Nothing tells the person the conversation is about to become expensive or forgetful. Usage shows
  tokens after the fact, not "you are at 82% of the window, compact now".

A person using Muster for real work feels all five within a week.

## Solution

Adopt the four pillars that make a coding-agent harness feel solid, in Muster's own Swift, under
the fences Muster already has:

1. **Long work becomes a job.** A teammate can start a command in the background, get a job id, read
   its output and stop it. A job is a first-class thing in the chat and in the teammate's panel; it
   is fenced like any command and killed when the app quits or the teammate is stopped.
2. **Context is a budget, managed before it breaks.** The harness knows the model's window, measures
   what it is about to send, warns the person early, clears old tool output first, and compacts
   before the provider refuses, not after.
3. **Tool schemas are a budget too.** The common tools stay in the prompt; rare ones are announced
   by name and fetched with one `tool_search` call when a step actually needs them.
4. **Every mutation can be undone.** Before a file is written or edited, the harness keeps the
   previous version, and the card offers "Restore" so the person can put it back.

The fences do not move: the same approval cards, the same sandbox profile, the same full-access
exception (ADR 0006). Jobs and tools added here are subject to them exactly like `run_command` is.

## User Stories

1. As a person, I want a teammate to start a dev server or a long build in the background, so that it can keep working while the command runs.
2. As a person, I want to see a running job in the chat with its command and how long it has been running, so that I know what Muster is doing.
3. As a person, I want a Stop button on a running job, so that I can end something that is going wrong without stopping the whole teammate.
4. As a teammate's owner, I want every background job to carry the same approval card as a foreground command, so that "background" is not a way around the fence.
5. As a teammate, I want to read a job's output in slices while it runs, so that I can react to a build error before the build ends.
6. As a teammate, I want to wait for a job to finish without polling in a loop, so that I do not burn a step every few seconds.
7. As a teammate, I want to see a job's exit code and last output when it ends, so that I can tell success from failure and report it honestly.
8. As a person, I want a job that is still running when the app quits to be stopped and marked interrupted, so that no command of mine outlives the app.
9. As a teammate's owner, I want a cap on how many jobs a teammate can run at once, so that one runaway teammate cannot fill the Mac.
10. As a person, I want a warning before the conversation fills the model's context window, so that I can compact or start a new chat without losing a step to an error.
11. As a teammate, I want old tool output to be cleared before the whole conversation is compacted, so that the recent work stays intact and the cheap fix is tried first.
12. As a teammate, I want compaction to keep the person's request, the decisions and the open work, so that I continue where I was instead of asking again.
13. As a person, I want a "Compact now" action next to the warning, so that I decide when the conversation is rewritten.
14. As a person, I want the Usage panel to show how full the context is, so that cost and memory are visible before they become a problem.
15. As a person, I want the harness never to send a prompt the model will refuse for length, so that long sessions do not fail for a reason the harness can see coming.
16. As a teammate, I want rare tools (Mac apps, computer use, vault, data cards) to be available by name and loaded when needed, so that my prompt is not crowded by tools for this step.
17. As a person, I want the token cost of tool schemas to go down for a normal teammate, so that a conversation buys more work for the same money.
18. As a teammate, I want a clear error when I call a tool I have not loaded, with the name of the tool to fetch, so that one wrong call is a cheap correction.
19. As a person, I want tools loaded once per conversation, so that the same search is not paid for on every step.
20. As a person, I want an edit or write card to offer "Restore", so that a wrong change is one click away from the previous content.
21. As a person, I want restoring a new file to remove it, so that undoing a creation leaves no empty leftovers.
22. As a person, I want the rest of my files untouched by a restore, so that undo is small and predictable.
23. As a person, I want checkpoints to clean themselves up, so that the support folder cannot grow without limit.
24. As a person, I want the fence and the approvals unchanged by all of this, so that the harness gets better without getting looser.
25. As a person, I want all of this to work with my own provider keys and local brains, so that no new service or dependency is needed.

## Implementation Decisions

### Harness invariants (apply to every milestone)

- The agent loop stays single-threaded in `AppModel` (MainActor); blocking pipes, process waits and
  file copies run off the main actor, never inside it.
- Every tool call goes through the same order: resolve workspace → approval decision → execute under
  the fence → bounded output (spill if long) → result turn. No new path may skip the approval or the
  fence; background jobs and deferred tools are no exception.
- Every state change renders: a job, a compaction, a restore and a cleared tool result each leave an
  `Activity` card or a chat line, so the person can tell what the harness did.
- Nothing polls: if the harness can be told, it is told. Tools get a wait-with-timeout instead of
  "sleep and look again".
- Long output is always bounded in memory (existing 1 MB cap and `ToolSpill`) and always readable
  back through a tool that names the slice the model asked for.
- New behaviour is additive to `state.json`: old state opens, new state carries new fields with
  defaults, and an old Muster reading a new file must not crash (decode defaults).
- No new package dependencies. Swift 6 strict concurrency; no `@unchecked Sendable` unless the type
  really is a lock-guarded buffer.

### Architecture: long work as jobs

**Split the command runner.** `CommandRunner` grows a start/await shape: starting a program returns
a `RunningCommand` with a thread-safe output buffer (one reader, as today), the `Process`, and a
`finish` continuation; awaiting it yields the existing `CommandResult`. Foreground `run` is
start-then-await, so both paths share one implementation and one set of sandbox, PATH, timeout and
output rules. The existing app-quit/kill path uses the same type.

**Job registry.** `AppModel` owns a `JobRegistry` (MainActor) keyed by a short job id. A `Job` holds
the agent id, the command line, the directory, the start date, its status (`running`,
`done(exit:)`, `stopped`, `interrupted`), the `RunningCommand`, and a short title for the card. Rules:

- A job was started by the `run_command` tool with `background: true`; that call still goes through
  the normal approval card, and the tool reply returns the job id and the first line of output.
- Background jobs are not persisted. At launch Muster marks any job in `running` state as
  interrupted (there are none, because the app quit stopped them; the line is for the state file).
- Stopping a teammate, quitting the app, or a new `stop` from the person terminates every job that
  teammate owns. Termination is SIGTERM, then SIGKILL after a short grace; the process group is
  killed so children do not survive.
- Caps: at most three running jobs per teammate and eight per app; starting one more answers with a
  clear error naming the running ones. A job has a wall-clock cap (two hours by default); at the cap
  it is stopped and the card says why.
- A job's output uses the same bounded buffer: tail kept for the card, full text spilled when it
  passes the limit, `job_output` reads by offset/limit or by "since the last read" for a running job.
- Job tools are read-only about the job and never prompt: `job_output(job_id, wait_seconds?, offset?,
  limit?)`, `job_kill(job_id)`, `job_list()`. Killing a job the teammate started needs no approval
  (it is stopping its own work); the card shows it.
- When a job ends while the teammate is still in a turn, the result is delivered as a harness turn
  like the plan line, so the model sees it without asking. When the teammate is not in a turn, the
  chat gets a "Job finished · exit N" line and the person can ask; `job_output` still reads it.

**Person-facing:** a running job card in the chat with command, elapsed time and Stop; a Jobs section
in the teammate's panel (running, finished, Stop/clear); a finished card with the last lines and
exit code. The empty state and all wording follow `GLOSSARY.md` (a job is a job, not a task or a
process).

### Architecture: the context budget

**Window table.** Add a small table of context windows by provider/model with a conservative default
(128,000 tokens when unknown). It is data in `MusterCore`, not a setting. The table lives next to the
provider presets so adding a model means adding a window.

**Measurement.** The harness already computes `PromptMakeup` and the provider reports input tokens;
use both. Keep `lastInputTokens` per conversation, updated from the provider's usage after each
request; before the first request use the `PromptMakeup` estimate (characters/4) scaled to the
model. The budget is a pure function: `ContextBudget.action(for: turns, tools, model, lastUsage)`
returning one of `.send`, `.microcompact`, `.compact`, `.refuse(reason)`.

**Thresholds** (percent of the model's window, with an absolute buffer floor):

- 70%: warn the person (a quiet line in the composer/Usage, not a modal) and offer "Compact now".
- 75%: microcompact before sending: clear tool results older than the last 12 results and the last
  4 turns; replace each with one short line (what it was for, how many characters were cleared, and
  how to get it again). Never split a tool call from its result. Then measure again.
- 85%: compact before sending using the existing digest compaction, plus a structured "what
  matters" header: the person's request, decisions made, files touched, open work. Then measure
  again; if still over, refuse with a message that names "Compact now" and "New chat".
- A prompt is never sent above 95% of the window, even after a provider error.
- `contextTooLong` stays as a last-resort safety net, but it must not be the first trigger; the old
  single-shot retry stays, with at most one retry per turn.
- Do not compact below 70%: a cache miss costs more than the tokens saved. Show cache hits in Usage
  (Muster already records cached tokens).

**Person-facing:** the Usage panel shows "Context: N% of the window" for the open conversation; the
composer shows the warning line once per threshold crossing; the chat ⋯ menu gets "Compact now"
(same place as clear/new chat).

### Architecture: deferred tool schemas

**Catalog split.** `workspaceTools` stays as-is; add a `ToolCatalog` that partitions the rest into
`always` and `deferred`. Always: files, command and jobs, plan, read_output, git, web, memory,
skills, choices/reactions, rooms/handoffs, connectors (they are already compacted by
`connector_tool_details`). Deferred in the first version: Mac apps, computer use, vault, data cards,
voice notes. The split is code, not a setting.

**Advertisement and loading.** Deferred tools appear in the prompt as a list of names with a one-line
description and are not callable until loaded. `tool_search(query)` accepts `select:Name,Name` or
keywords and returns the full JSON schemas for the matches (capped, e.g. six). Loaded schemas stay
loaded for the rest of the conversation (cleared when the conversation is cleared or compacted into a
new context) and are then sent like any other tool. A call to a known-but-not-loaded tool returns a
tool error naming the tool and telling the model to `tool_search` it; it never crashes the turn.
`PromptMakeup` must keep reflecting the real tool block sent.

### Architecture: checkpoints and restore

**Storage.** A `Checkpoints` store under Muster's support folder, keyed by teammate. Before a
`write_file` or `edit_file` changes a file, the harness records a snapshot: the workspace-relative
path, whether the file existed, the previous bytes, the time and the chat message id. Restore uses
the same path resolution and the same fence as a write; a path outside the workspace is refused.
Snapshotting a restore itself is required, so undo is undoable.

**Retention.** Keep the last 100 snapshots per teammate and never more than 200 MB; prune at launch
and after each snapshot, oldest first. A pruned snapshot removes its Restore affordance; the card
says "too old to restore" rather than failing later.

**Person-facing.** Edit and write cards whose snapshot exists show a small "Restore" action; choosing
it puts the previous content back and leaves a line in the chat ("Restored path to before this
step"). Restoring a creation removes the file if it still matches what the step created; if the file
changed since, restoring still wins (the person asked), and the card warns once. No model tool for
restore: this is the person's undo, not the teammate's.

### Milestones

Work in this order; each milestone is shippable on its own and leaves the suite green.

1. **M1 — Jobs.** `RunningCommand` split, `JobRegistry`, `run_command(background:)`, the three job
   tools, job cards and the panel section, caps and cleanup, tests.
2. **M2 — Context budget.** Window table, `ContextBudget` function, measurement, microcompaction,
   compaction-before-send, warnings and "Compact now", Usage percentage, tests.
3. **M3 — Deferred tools.** Catalog split, `tool_search`, loaded-set lifecycle, error for unloaded
   calls, token measurement, tests.
4. **M4 — Checkpoints.** Snapshot store, hook into write/edit, Restore action, retention, tests.

The follow-up practices from the same study that this spec deliberately leaves out — declarative
allow/deny/ask permission rules with a project-file that can only narrow, an enforced plan mode,
a shared task board with async handoffs, LSP code intelligence, USD cost estimates, prompt-cache
break detection, structured model-written compaction summaries, memory consolidation and prompt
suggestions — each deserve their own spec once these four are in.

## Testing Decisions

Test external behaviour at the highest seam that can see it; do not test private helpers or exact
wording except where the wording is the contract (tool errors, the fence).

- **Seam 1 — commands and jobs, at the `MusterCore` API:** start a real `/bin/zsh` command in the
  background in a temporary workspace, read its output, see the exit code, stop a `sleep`, and check
  that a stopped job is dead. Prior art: `CommandTests` in the existing suite.
- **Seam 2 — the context budget, as a pure function:** feed synthetic turns and tools with a fake
  window and check the chosen action, the thresholds, that a tool call is never separated from its
  result, that compaction happens before a request rather than after an error, and that a refused
  prompt is never sent. This is the one place a pure function with a fake usage number is the right
  test.
- **Seam 3 — deferred tools, at the tool boundary:** a deferred tool is absent from the advertised
  set, `tool_search` returns its schema, the schema then equals the always-on one, an unloaded call
  returns the documented tool error, and `PromptMakeup.tools` drops for a representative teammate.
  Prior art: the connector-details tests.
- **Seam 4 — checkpoints, with a real temporary workspace:** edit a file, restore it, see the
  previous bytes; create a file, restore, see it gone; prune, see the restore affordance disappear;
  a path outside the workspace is refused. No mocks of the file system beyond a temporary folder.
- **Seam 5 — the harness in `AppModel`, with `ScriptedProvider`:** a turn that starts a background
  job sees the job id; the next step reads its output; a job that ends mid-turn arrives as a harness
  turn; crossing a context threshold injects the compaction turn and the provider receives fewer,
  shorter turns; the provider is never sent an over-window prompt.
- **UI:** snapshot states for a running job card, a finished job, the context warning line, the Usage
  percentage and an edit card with Restore, in light and dark. Refresh `docs/screenshots/` only if
  the main window changes.
- The suite must remain usable inside a nested sandbox and with `sandbox-exec` missing, exactly as
  the current tests are; new tests that run commands follow the same guards.

## Out of Scope

- Hooks and a plugin system; auto-classifying approvals; `bypass`/`don't ask` permission modes. They
  would widen what a model can do without the person, which is against ADR 0006.
- Rewriting the approval UX beyond the job card, or changing what Ask/Auto/Full access mean.
- A remote/IDE bridge, terminal emulation, or a session server.
- Persisting jobs across app launches, or resuming a dead process.
- LSP, worktrees, cost in dollars, task boards, subagent presets, prompt suggestions.
- Any new third-party dependency, including Swift packages.

## Further Notes

- The practices and architecture above come from studying a mature coding-agent harness's behaviour
  and public material, not its code: no code, prompts or wording from it enter Muster (clean-room,
  ADR 0001). Names in this repo stay Muster's own.
- The harness is the product. If a milestone has to trade something away, trade speed, not the fence,
  not honest reporting, and not the person's ability to see what happened.
- Keep the commit style of the repo (one sentence that says what changed for the person) and update
  `docs/adr/` and `AGENTS.md` when a decision here changes how a future agent should work. New
  interface words ("job", "checkpoint", "compact") go into `GLOSSARY.md`.

## Definition of Done (every milestone)

```sh
swift build                     # no warnings
./scripts/test.sh               # all tests, including the new seams
```

Plus: the previous behaviour still works (a foreground command, approvals, full access, connectors,
handoffs); `git diff --check` is clean; old `state.json` still opens; snapshots looked at in light and
dark for any new UI; the ADR/AGENTS/GLOSSARY updates named above; and no code, prompt or wording from
the reference harness — only its practices.

---

# Appendix A — Architecture and contracts (the implementation map)

This appendix is Muster's own design, written from the harness practices above. It is not a copy of
any source: the type shapes and flows are the decisions, and the implementing agent writes the Swift
against Muster's existing conventions.

## A.1 Where the pieces sit

```mermaid
flowchart LR
  UI[MusterUI<br/>chat cards · panel · composer] --> Model[AppModel @MainActor]
  Model --> Loop[Turn loop<br/>rounds · steering · verify]
  Loop --> Providers[ChatProvider<br/>streaming]
  Loop --> Pipeline[Tool pipeline]
  Pipeline --> Approval[Approval cards<br/>ADR 0006]
  Pipeline --> Files[Workspace file tools]
  Pipeline --> Runner[CommandRunner]
  Runner --> Fence[sandbox-exec profile<br/>or outer fence]
  Pipeline --> Jobs[JobRegistry]
  Jobs --> Runner
  Loop --> Budget[ContextBudget]
  Budget --> Compression[Microcompaction + Compaction]
  Pipeline --> Catalog[ToolCatalog + tool_search]
  Pipeline --> Checkpoints[CheckpointStore]
  Model --> State[StateStore<br/>state.json]
  Model --> Usage[UsageLedger<br/>PromptMakeup]
```

- The **loop** and every decision stay on the main actor. Pipes, process waits and byte copies run
  on their own queues; anything crossing back is `Sendable` or a lock-guarded buffer.
- **Runner** is the only place that starts processes. Foreground and background commands share it;
  nothing else may spawn a shell.
- **Jobs** own long-lived `RunningCommand`s; they do not own approvals (the tool call already got
  one) and they do not bypass the fence.
- **Budget** is pure and side-effect free; the loop decides when to act on it.
- **Catalog** decides what the model sees, not what the pipeline can execute; execution always
  re-checks the tool is known and loaded.
- **Checkpoints** sit between the file tools and the workspace write, on the same resolved path.

## A.2 The turn loop (unchanged shape, new decisions)

```mermaid
sequenceDiagram
  participant P as Person
  participant M as AppModel
  participant B as ContextBudget
  participant L as Model
  participant T as Tool pipeline
  P->>M: message
  M->>M: build turns + tools + deferred names
  loop each round (bounded)
    M->>B: action(turns, tools, window)
    B-->>M: send | warn | microcompact | compact | refuse
    M->>M: apply action, maybe append harness note
    M->>L: stream
    L-->>M: text / tool calls / usage
    M->>T: run calls (approval, fence, bounded output)
    T-->>M: results (+ job ids)
    M->>M: append results, plan, verification nudge, repeat reminder
  end
  M-->>P: final answer + cards
```

The loop changes in three places only: it consults the budget before every request, it offers jobs
and deferred tools to the model, and it writes checkpoints before file mutations.

## A.3 Commands and jobs

**Runner split (one implementation, two callers).**

```swift
// CommandRunner — shape, not final code.
public final class RunningCommand: @unchecked Sendable {
    public let process: Process
    public let startedAt: Date
    public var isRunning: Bool { process.isRunning }
    public func finish() async -> CommandResult   // idempotent: one continuation
    public func terminate()                        // SIGTERM, then SIGKILL after a grace
}

public enum CommandRunner {
    static func start(_ program: [String], in directory: URL,
                      timeout: TimeInterval, sandboxed: Bool) -> RunningCommand
    // run(...) is start + await finish; every existing caller keeps its signature.
}
```

- `start` builds the `Process` exactly as `execute` does today: sandboxed or not, PATH, custom
  environment, `currentDirectoryURL`, one reader on a serial queue, bounded buffer.
- `finish` resumes once, after the reader reaches EOF, with the same `CommandResult` (output,
  exit code, timed out, timeout).
- A start failure (bad executable) resumes with the existing "Could not start the shell" result.
- The foreground timeout stays in `RunningCommand`; the background wall-clock cap belongs to the
  registry.

**Job model and lifecycle.**

```swift
public struct Job: Identifiable, Sendable {
    public enum Status: Sendable, Equatable {
        case running
        case done(Int32)          // exit code
        case stopped              // person or teammate asked
        case failed(String)       // could not start
    }
    public let id: String         // "j-" + four hex, stable for the chat
    public let agentID: UUID
    public let command: String    // one line, truncated for the card
    public let startedAt: Date
    public var status: Status
    public var tail: String       // last ~8 KB, for the card and job_output
    let running: RunningCommand   // internal
}

@MainActor
public final class JobRegistry {
    public var onFinish: ((Job) -> Void)?          // AppModel posts the harness line
    public func start(_ command: [String], in directory: URL, agentID: UUID,
                      title: String, sandboxed: Bool) throws -> Job
    public func output(_ id: String, since: Int?, limit: Int) -> (text: String, cursor: Int, job: Job)?
    public func kill(_ id: String)
    public func jobs(for agentID: UUID) -> [Job]
    public func stopAll(for agentID: UUID)
    public func shutdown()                          // app quit: stop everything
}
```

```mermaid
stateDiagram-v2
  [*] --> running: approved + started
  running --> done: process exits (any code)
  running --> stopped: job_kill / teammate stop / app quit
  running --> failed: could not start
  done --> [*]
  stopped --> [*]
  failed --> [*]
```

- Output: the job keeps the last 8 KB in memory for cards and quick reads and appends the full text
  to a spill file (the existing `ToolSpill` root, one file per job). `job_output` reads the file by
  offset/limit or by "since the cursor I returned last time". A 50 MB cap stops appending with a
  final line saying output was cut.
- Caps and cleanup: 3 running jobs per teammate, 8 per app, two-hour wall clock, kill the process
  group on stop, `stopAll` on teammate stop and on app quit, no persistence across launches.
- Notifications: when `onFinish` fires and the teammate is in a turn, the line goes in like the
  plan/steering turns: `[Muster harness] Job j-3f2a finished with exit 0. Read it with job_output.`
  If the teammate is not in a turn, the chat gets the same line as a normal assistant note and the
  card is enough; no automatic turn is started by a job (unlike routines, which the person asked
  for).

**Tool surface (decision-rich shape).**

```json
{
  "run_command": { "command": "string", "reason": "string", "timeout": "int 1..600",
                   "background": "bool, default false" },

  "job_output": { "job_id": "string", "wait_seconds": "int 0..120, default 0",
                  "since": "int cursor from the previous call, optional",
                  "limit": "int lines, default 200, max 1000" },

  "job_kill": { "job_id": "string" },

  "job_list": {}
}
```

- `run_command(background: true)` still gets the normal approval card (command, reason, Run/Deny);
  the reply is one line: `Started job j-3f2a: <command>. It keeps running after this call; use
  job_output to read it.` The job card appears in the chat immediately.
- `job_output(wait_seconds: n)` blocks the call up to n seconds for new output or completion; that
  is the "notification without polling" seam. It returns status + exit code + the slice + a cursor.
- `job_kill` needs no separate approval (it stops the teammate's own work) and is always available.
- Errors are tool results, never thrown: unknown job, already finished, output too old (pruned),
  caps reached (names the running jobs and how to stop them).

## A.4 The context budget

```mermaid
flowchart TD
  A[before a request:<br/>turns + tools + window] --> B{tokens / window}
  B -->|>= 95%| R[refuse: message with<br/>Compact now / New chat]
  B -->|>= 85%| C[compact into structured digest]
  C --> B
  B -->|>= 75%| MC[microcompact old tool results]
  MC --> B
  B -->|>= 70%| W[warn person once per crossing]
  W --> S[send]
  B -->|< 70%| S
```

```swift
public enum ContextAction: Equatable, Sendable {
    case send
    case warn(percent: Double)     // send, plus a quiet warning once
    case microcompact              // clear old tool results, then re-measure
    case compact                   // rewrite into the digest, then re-measure
    case refuse(reason: String)    // never send above the ceiling
}

public enum ContextBudget {
    static let warnAt = 0.70, microcompactAt = 0.75, compactAt = 0.85, ceiling = 0.95
    static let defaultWindow = 128_000        // unknown model
    public static func window(for model: String) -> Int
    public static func action(turns: [ChatTurn], tools: [ToolSpec], model: String,
                              lastInput: Int?) -> ContextAction
    public static func tokens(turns: [ChatTurn], tools: [ToolSpec]) -> Int
}

public enum Microcompaction {
    static let keepResults = 12, keepTurns = 4
    public static func apply(_ turns: [ChatTurn]) -> [ChatTurn]
}
```

- `window(for:)` is a table next to the provider presets: known model → its real window, unknown →
  `defaultWindow`. Conservative on purpose; a wrong small number compacts early, a wrong large one
  fails a request.
- Measurement: if the provider gave a real input count for this conversation, that wins; add the
  delta from `PromptMakeup` since that request. Before the first request use the estimate.
- Microcompaction: walk from the oldest turn, keep the first system turn, the last `keepTurns`
  turns and the last `keepResults` tool results; replace other tool results with
  `[Muster cleared an old tool result: <n> characters, from <tool>. Re-run it or use read_output if
  it matters.]`. Never remove a tool call without its result or vice versa; never touch a
  `read_output`/`job_output` result the model asked for in the last three turns.
- Compaction: reuse the existing digest, with a deterministic header the model reads first:
  `[The person]` last two user asks, `[Decisions]` plan standing + memory lines already in the
  prompt, `[Files]` paths touched by write/edit since the last compaction, `[Open]` the last
  assistant line and any pending job ids. No model call in this milestone.
- A provider `contextTooLong` stays as the safety net; the old single retry remains, and a second
  failure in the same turn is a person-facing error, not a loop.
- Cache: below 70% do nothing (a cache miss costs more than the tokens saved). Do not compact right
  after a new turn unless a threshold is crossed.

## A.5 Deferred tools

```mermaid
sequenceDiagram
  participant M as Model
  participant H as Harness
  participant C as ToolCatalog
  H->>M: always tools + deferred names (name + one line)
  M->>H: tool_search("select:look_at_app")
  H->>C: match + full schema
  C-->>H: schemas (<= 6)
  H-->>M: full JSON schemas; loaded for this conversation
  M->>H: look_at_app(...)  (now executable)
  M->>H: click_in_app(...) before loading anything
  H-->>M: tool error: "click_in_app is deferred; call tool_search first"
```

```swift
public struct DeferredTool: Sendable {
    public let name: String
    public let summary: String      // one line, what it is for
    public let spec: ToolSpec       // the real schema, held back until loaded
}

public enum ToolCatalog {
    public static func split(for agent: Agent) -> (always: [ToolSpec], deferred: [DeferredTool])
    public static func search(_ query: String, among: [DeferredTool], limit: Int = 6) -> [ToolSpec]
}
```

- Always: files, `run_command`/jobs, plan, `read_output`, git, web, memory, skills, choices,
  reactions, rooms/handoffs, connector tools. Deferred (first version): Mac apps, computer use,
  vault, data cards, voice notes.
- The prompt gets the deferred names and one-line summaries from the harness, plus the `tool_search`
  tool. The loaded set lives on the conversation (`loadedTools: [String]`, Codable, default empty)
  and is cleared with the conversation; compaction keeps it.
- `search` accepts `select:Name,Name` (exact) or keywords scored against name and summary; returns
  at most six specs, deduped, and says which names matched nothing.
- The pipeline re-checks `loaded` before executing; an unloaded call is a tool error, never a crash.
  Loading a schema does not widen the fence: the tool still gets the approval it always gets.
- `PromptMakeup.tools` is the measurement; M3 is accepted only when a representative project
  teammate drops its tool block by at least 25%.

## A.6 Checkpoints and restore

```mermaid
sequenceDiagram
  participant M as Model
  participant H as Harness
  participant C as CheckpointStore
  participant W as Workspace
  participant P as Person
  M->>H: edit_file(path, old, new)
  H->>C: record(before: path, messageID)
  C->>W: read current bytes (or absent)
  H->>W: apply edit under the fence
  Note over H: card shows the diff and offers Restore
  P->>H: Restore
  H->>C: snapshot current state (undo of undo)
  H->>C: restore(checkpoint, in: workspace)
  H-->>P: "Restored path to before this step"
```

```swift
public struct Checkpoint: Codable, Sendable, Identifiable {
    public let id: UUID
    public let agentID: UUID
    public let path: String          // workspace-relative, resolved before recording
    public let existed: Bool
    public let createdAt: Date
    public let messageID: UUID?      // the card that made the change
}

public struct CheckpointStore: Sendable {
    public init(root: URL)                                  // Application Support/Muster/Checkpoints
    public func record(before path: String, in space: Workspace, messageID: UUID) throws -> Checkpoint
    public func snapshot(for messageID: UUID) -> Checkpoint?
    public func restore(_ id: UUID, in space: Workspace) throws
    public func prune(now: Date = .now)                     // 100 per teammate, 200 MB total
}
```

- Layout: `<root>/<agentID>/index.json` (checkpoints, newest last) plus one content file per
  checkpoint; `existed == false` stores no bytes and restore removes the file.
- Record **before** the mutation, through the same path resolution as the file tools: anything that
  resolves outside the workspace is refused (no snapshot, no card).
- Restore goes through the workspace write fence, records a checkpoint of the current state first
  (undo is undoable), and leaves a chat line. Restore is a person affordance only: there is no
  model tool for it, matching "the person's undo, not the teammate's".
- Prune at launch and after each record; a pruned checkpoint makes the card say "too old to restore"
  instead of offering a dead button.
- The checkpoint index is data on disk, not in `state.json`; deleting a teammate deletes its folder.

## A.7 Integration points in the existing harness

| Where the loop already does something | What it adds |
|---|---|
| Build the tool list for a turn | `ToolCatalog.split`, include loaded deferred specs, append the deferred names block |
| Before each provider request | `ContextBudget.action`; apply microcompact/compact; record the warning for the composer |
| `runTools` for `run_command` | if `background`, start a job (approval already happened) and return the job line; else `RunningCommand` |
| Tool dispatch | `job_output`, `job_kill`, `job_list`, `tool_search`; unknown/deferred error text |
| After a successful `write_file`/`edit_file` | `CheckpointStore.record` before the mutation, card gets the restore affordance |
| Card action | Restore → checkpoint restore + line |
| New chat / clear | clear the loaded deferred set for that conversation |
| Teammate stop / app quit | `JobRegistry.stopAll` / `shutdown`, checkpoint prune at launch |
| Usage recording | context percent of the current conversation; cache hit line |

Back-compat: `Job` and the loaded set are never in `state.json`; the loaded set is a new Codable
field on the conversation with a default, so old files decode. No schema version bump is needed.

## A.8 UI surface and wording

| Surface | Copy (final wording follows `GLOSSARY.md`) |
|---|---|
| Chat card, running job | "Running in the background · <command>" + elapsed + Stop |
| Chat card, done job | "Finished · exit 0" + last lines + "Read it" (focuses the job) |
| Chat card, stopped job | "Stopped by you" |
| Panel section | "Jobs" with running first, Stop and Clear |
| Composer warning | "Context 78% · Compact now" once per crossing; stays until dismissed |
| Editor / write card | "Restore" action, "Restored to before this step" line after |
| Tool error | "`<name>` is deferred. Call tool_search with select:`<name>` first." |
| Usage | "Context: 78% of 200k" for the open conversation |

New snapshot states for `MusterSnapshot` (one per flag): running job card, finished job card, context
warning + composer, edit card with Restore, Usage with context percent. Light and dark. The
implementing agent adds the flags to `AGENTS.md`'s snapshot command list.

## A.9 Edge cases to get right

| Case | Decision |
|---|---|
| Job command writes gigabytes | full text to the spill file, 50 MB cap, card keeps the tail, final line says it was cut |
| Job still running when the person quits | `shutdown()` terminates the process group; nothing to resume |
| Person stops the teammate mid-job | `stopAll(for:)`, cards mark "stopped by you", turn returns cleanly |
| Approval denied for a background command | no job is created; the reply is the normal denial line |
| Output requested for a pruned job | tool error naming the job and saying the output is gone; card stays with status |
| Model calls a deferred tool without loading it | tool error, no execution, no approval card |
| Model calls `tool_search` with nothing matching | result says so and lists the deferred names |
| Context crosses two thresholds in one request | apply the higher action only, then re-measure; warn once |
| Provider reports a window we do not know | 128k, and the refusal message names the model so the person can report it |
| Compaction happens during a handoff/room turn | allowed; the compaction note is local to that conversation |
| Restore a file that changed since the edit | allowed (the person asked), with one-line warning on the card |
| Restore a path now outside the workspace (renamed/removed) | refused with a clear message |
| Snapshot of a binary file | store bytes as-is, cap a single snapshot at 25 MB, refuse larger |
| Full access teammate | jobs and deferred tools still apply; commands run unfenced exactly as today |

## A.10 Milestone acceptance tests (names the implementing agent writes)

**M1 — jobs**
- `aBackgroundCommandReturnsAJobAndKeepsRunning`
- `jobOutputReadsOutputWhileItRuns` / `jobOutputWaitsWithoutPolling`
- `jobOutputSeesTheExitCode` / `stoppingAJobKillsTheProcess`
- `jobsAreCappedPerTeammate` / `stoppingTheTeammateStopsItsJobs`
- `aDeniedBackgroundCommandCreatesNoJob` / `jobOutputForAnUnknownJobIsAToolError`
- UI: snapshot of running, done and stopped cards; panel section.

**M2 — context**
- `unknownModelsUseTheConservativeWindow`
- `underSeventyPercentSends` / `seventyPercentWarnsOnce` / `warningStaysUntilDismissed`
- `seventyFivePercentMicrocompactsBeforeSending`
- `eightyFivePercentCompactsBeforeSending` / `twoThresholdsApplyTheHigherOne`
- `neverSendsAboveTheCeiling` / `microcompactionKeepsToolCallPairs`
- `digestMentionsTheAskDecisionsFilesAndOpenWork`
- UI: usage percent and composer warning snapshots.

**M3 — deferred tools**
- `deferredToolsAreAdvertisedBySummaryNotSchema`
- `toolSearchLoadsTheFullSchema` / `toolSearchSelectsByName`
- `aCallToAnUnloadedDeferredToolExplainsItself`
- `loadedToolsStayForTheConversationAndClearWithIt`
- `theToolBlockShrinksForARepresentativeTeammate`

**M4 — checkpoints**
- `anEditRecordsThePreviousBytesAndRestoresThem`
- `restoringACreationRemovesTheFile`
- `restoreRefusesAPathOutsideTheWorkspace`
- `restoreIsItselfUndoable` / `pruneStopsOfferingOldSnapshots`
- UI: edit card with Restore; restored line.

The suite must keep passing plain and nested, as it does today. Prior art: `CommandTests`,
`HarnessToolTests`, `FullAccessTests` and the snapshot harness.
