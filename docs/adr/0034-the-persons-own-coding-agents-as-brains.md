# The person's own coding agents can be brains, for personal use

ADR 0020 kept Claude off `claude -p`: Anthropic's terms do not let a third-party app route
requests through a Claude plan. The person who owns this copy of Muster asked for it anyway, for
use on their own Mac and never in a build that goes to anyone else. So Claude Code is a brain
here, labelled **Personal use only** in Settings and in the teammate editor. A build meant for
other people must take it out, or keep Claude on an API key as before.

OpenCode is open source and runs whatever providers the person set up in it; it carries no such
limit. ChatGPT stays on Sign in with ChatGPT (ADR 0020), not `codex exec`, whose sandbox cannot
switch its own shell off.

**How a turn runs.** Each answer is one run of the tool in its documented headless mode, started
in an empty folder under the temporary directory, so it finds no project of the person's:

- Claude Code: `-p --output-format stream-json --include-partial-messages` with `--tools ""`,
  `--strict-mcp-config`, `--setting-sources local`, `--disable-slash-commands` and
  `--no-session-persistence`. No tools, no MCP servers, no user hooks, nothing remembered. The
  prompt goes in on standard input; the teammate's instructions are `--system-prompt`.
- OpenCode: `run --format json --pure` with `OPENCODE_CONFIG_CONTENT` switching every tool off.
  It retries a refusing provider (a used-up free plan) without printing an error, so Muster also
  reads its error log and ends the answer on the first refusal.

The tools take one message, so earlier turns are written out as a transcript before the latest
one. The teammate chats: Muster's own tools are not offered to these brains, the same as the
ChatGPT plan, so nothing it does reaches past the fences of ADR 0006.

**Finding and updating.** Apps opened from the Dock get a short PATH, so the usual install
folders are searched by name. Settings asks each tool its version and the npm registry for the
newest one (a read with nothing about the person in it) and offers the tool's own updater.

**Update (2026-11-09).** OpenCode's free models refuse a session with no tool at all ("free usage
limit reached"), so `read` stays on and every other tool stays off; reads outside the empty folder
the brain starts in are denied (`permission.external_directory`). The teammate still reaches
nothing of the person's (ADR 0006). The others are off by the wildcard (`"*": false`, then
`"read": true`), not by name: OpenCode allows any tool it is not told about, and a list of names
left its web search on.

**Update (2026-11-09, own tools; clarified 2026-11-12).** A full-access teammate on Claude Code and
with a project runs in that project with its own tools and without permission prompts, so the
Claude plan can write code and run the project's checks from Muster (personal use only). Choosing
Claude Code turns full access on and the interface does not offer to turn it off; a teammate that
wants approvals uses the Anthropic API key provider instead. In a room, this teammate runs its turn
with those same tools in its configured project; the other room members do not gain access to them.
API-backed teammates keep using the room's fenced Muster tools, and `work_on_it` routes their work to
their own chat. OpenCode, Codex and ChatGPT plan turns in rooms remain chat-only.
