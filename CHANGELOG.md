# Changelog

What changes in each release, in the words you see in the app. Muster follows
[Semantic Versioning](https://semver.org); while it is 0.x, a minor version may change behavior.

## 0.1.0 (unreleased)

The first public release.

### A crew on your Mac

- Teammates, each with a job, its own instructions and its own brain: Anthropic, OpenAI, xAI,
  DeepSeek, Gemini, OpenRouter, Mistral, Groq, Kimi or any OpenAI-compatible endpoint with your own
  key; your ChatGPT plan through Sign in with ChatGPT; OpenCode and Ollama on this Mac.
- Handoffs: a teammate asks another and gets the answer from that teammate's own brain and memory,
  with a clear outcome (done, blocked, needs your decision).
- Rooms: several teammates in one thread pass the floor by @mention. A follow-up that names nobody
  goes to whoever answered last. Rooms keep their own memory and can be compacted locally.
- Quick Ask (⌥Space): one line to any teammate or room from anywhere on the Mac.
- "Waiting for you": every approval, held handoff, choice and pull request that needs you, in one
  place in the sidebar and the menu bar.

### Work on your code, fenced

- A teammate pointed at a project searches, reads and edits with exact-text edits, shows each diff,
  and can restore any file it changed.
- Commands wait for your Run and run in a sandbox, unless you give that teammate full access.
- Ship PR cards: a teammate asks before merging a pull request; the card follows the PR on GitHub
  and folds to Shipped once it merges.
- Parallel reviews: paste a pull request link in a room and each teammate reviews it on its own
  brain.

### Your tools and your day

- Email as an editable card, sent from your own mailbox only when you click Send.
- Gmail, Calendar, Drive, Docs and Sheets through your own Google Cloud client.
- Connectors: GitHub, Linear, Notion, Stripe, Supabase, Sentry, Vercel, Figma, Firecrawl and any
  MCP server; reads can be trusted, anything that writes waits for your yes.
- Routines, check-ins and reminders a teammate sets for itself, quiet unless there is something
  worth saying.
- Choice cards with pictures and a free-text "Other…", plans ticked off as they go, tables and
  charts.
- Voice notes and calls; Telegram and Slack reach the crew from your phone, and approvals still
  wait for you on the Mac.
- Daytona cloud computers per teammate, with a card before every create, command and delete.

### Private by default

- Keys and secrets in the Keychain, never in the state file or logs. No telemetry.
- Zero-token local compaction, a per-answer timeline, and token usage by teammate and brain.
