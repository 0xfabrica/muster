# The harness plans, checks its work and stops honestly

Ideas taken from DeepSeek Harness's published documentation (MIT; github.com/deepseek-ai/
deepseek-harness): a plan kept as state, a round budget that warns before it ends, a definition of
done taken from the project, long tool output saved and read back, and a reminder when a call
repeats. Its harness is TypeScript on a plugin kernel; nothing of it is used here, only the
decisions, restated for Muster's loop and cards. Every tool name, limit and string below is our own
design.

The old loop gave every teammate the same budget: six model calls, then silence. It could not tell a
teammate on step four from one that had wandered off, and it had no way to say an answer was cut
short. Plans lived in prose inside the answer, where they counted against the 40-message window and
were gone by the next turn.

**A plan, not a monologue.** `update_plan` is available in every private chat; rooms have no tools,
so no plan there. A teammate writes the steps of a bigger job as a short list, at most 12 items of
140 characters, and marks them pending, in progress or done as it goes. The list is a message in the
conversation, drawn as a Plan card headed "Plan" with a count ("2 of 5 done") that fills in place.
The newest unfinished plan is also put in front of the model at the start of every step, so a long
job keeps its shape after the card's message leaves the window. A new turn writes a new card; the
old one stays in the chat as a record.

**Rounds are a budget, not a cliff.** ADR 0004 set six model calls per answer. It is now eight in a
chat and 24 when the teammate works in a project, where reading code and running a build take more.
At two steps left and again at one, the harness tells the teammate to wrap up. If an interactive
turn still calls a tool at the usual limit, it gets one automatic continuation with an equal budget
and is told to finish the same request. The hard caps are 16 steps in chat and 48 in a project;
scheduled routines keep their usual budget. At the cap, the turn ends with a **Continue** pick in a
private chat; a handoff is marked incomplete. This lets a long requested audit or coding task finish
without a click while bounding additional model spend. The handoff depth limit, and the rule that
other tools run one at a time, still hold.

**Done means the project's check ran.** When the workspace is a project, the teammate reads the
project's own brief: the first of `AGENTS.md`, `CLAUDE.md` or `MUSTER.md` that exists, up to 8,000
characters. The brief is context, not authority: it cannot change how approvals are asked, the
secret rules, or what the teammate may touch. A check command is detected from what the project
already holds: `./scripts/test.sh` when that file exists beside a `Package.swift`, `swift build`
otherwise, `npm test` when `package.json` has a test script, `cargo test` for `Cargo.toml`,
`make test` for a `Makefile` with a test target. The prompt then carries the person's own rule: a
change is done when the check passes without warnings, the tests pass when the project has them, and
a build or test is never claimed to pass without exit code 0. If a turn changed files and the check
did not run after the last edit, the harness says so once. It advises; it never blocks. A project
with none of those files gets the plain instruction to build and test with `run_command` and say
what it could not verify, because a made-up command is worse than none.

**A repeated call gets a nudge, not a wall.** The third identical call in a row, and the fifth, add
a note telling the teammate to read the last result and change approach. Calls that ask the person,
or write a memory or a plan, are left alone; the count lives in memory and starts again each turn.
It is advice, never a veto: a build can be run twice on purpose.

**Long output keeps its head, tail and the file.** A tool result over 12,000 characters keeps its
first 4,000 and last 2,000 inline, with a note naming the file that holds the whole text;
`read_output` reads it back, by name or with offset and limit. `read_file` takes offset and limit
too and numbers its lines. Every command result ends with exactly one marker: `[exit code: 0]` when
it worked, `[exit code: N]` otherwise, or `[timed out after 60s]`. A workspace tool failure starts
with `Error:`. A failure is a result the model can read and fix, not the end of a turn; a tool name
that does not exist is answered with the names that do. The saved files sit in Muster's support
folder, one per teammate, so nothing extra appears in the person's project, and ones older than a
week are deleted at launch.

**Compacting replaces silent dropping.** When the context is too long, once, the harness keeps the
instructions, a digest of the turns it removed, and the turns from the last message from the person
on (at least ten), with the tool results it keeps shortened to 800 characters. The kept window
starts at a person's turn so a tool call and its results are never split.

**What we did not do.** Parallel tool calls: one approval card can still hold a whole step, and
ordering a step's approvals is its own design. Anonymous subagents: Muster delegates to a named
teammate, and that is the product. Token accounting: Muster counts messages, not tokens, and a
made-up count would be worse than none. A team task board: handoffs and rooms cover a crew of two or
three, and a board pays off only for many teammates on one project. Unbounded auto-continue goals:
an answer gets one extra bounded round, then asks the person before continuing again. Plan mode with
a review gate before edits: that is a second card family and a larger change, and the plan card goes
first. Each of these can land later without undoing anything here.

The person sees the shape of a job now: a plan card that fills in, and an honest line instead of a
cut-off answer. The costs are a plan message in the conversation, and a detected check command that
can be wrong for an unusual project; the teammate is told to say what it could not verify rather
than pretend.
