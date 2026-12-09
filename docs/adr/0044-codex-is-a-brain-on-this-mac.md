# Codex is a brain on this Mac

ADR 0034 made the person's own coding agents brains: Claude Code and OpenCode, started in their
documented headless mode. Codex joins them, so a ChatGPT sign-in (free or paid) answers through
OpenAI's own command-line tool instead of Muster holding that sign-in itself.

**How it runs.** `codex exec --json`, in an empty folder, read-only, without saving the session,
without the person's own `config.toml` or rules (so their default model, MCP servers and
plugins stay out), and with every tool of its own off: shell, apps, plugins, the browser,
computer use and web search. The teammate chats; Muster's own tools stay fenced (ADR 0006).
No model is named unless the person picks one, so the plan's own default answers. Pictures go as
files. Its finished answer and its reasoning are read from `item.completed`; its own warnings
are skipped; a failed turn shows the service's own words.

**Its plan's limits** are not in this output, so Usage lists Codex with "Shows after a teammate
answers through it" until a figure arrives by another way.

**Gemini CLI next, not now.** Google's own CLI signs in with a Google account and has a free
quota; it fits the same mould. It waits until it can be tried on a Mac that has it, rather than
shipping flags no one has run.
