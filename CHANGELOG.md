# Changelog

What changes in each release, in the words you see in the app. Muster follows
[Semantic Versioning](https://semver.org); while it is 0.x, a minor version may change behavior.

## Unreleased

### Live & Drive

- Switch between voice and typed instructions during Live, even with the microphone muted.
- Remove a queued instruction or clear the queue. Approval cards still need a click.
- Pause Drive and resume when ready. Double-tap Escape or press Command-Shift-Period to stop.
- Adjust pointer speed and the screen edge glow in Mac Apps settings.

### Rooms that answer who you mean

- "The rest", "everyone but CMO", "guys" or "¿qué opináis?" wake those teammates at once, and a name
  works without the @. Everyone writing shows in the header and the sidebar.
- A teammate that saves a memory or takes work on without a word is asked for its answer, instead of
  leaving the room silent.
- Teammates named together answer at once, and a bare "?" goes to whoever still owes you an answer.

### Clearer to use

- The card under a teammate's name searches every model of every provider you have ready.
- Deleting a teammate, a room, a conversation, a connector or a key asks first and says what goes.
- Import Teammates shows the formats it reads, takes a drop, and previews who is inside.
- Nothing flashes dark as the pointer leaves it.
- Tables open with search, three row heights, states in color and export to Markdown or CSV, and no
  longer slow down typing in their chat.
- The notch shows who waits for you, who works and on what, and who answered, and opens by itself
  when something comes while you are in another app.
- Long answers have more air, and only the name or link under the pointer lights up.

### Pictures and videos

- `make_image`: a teammate makes or edits a picture with your own Gemini key (Nano Banana 3) or
  OpenAI key (GPT Image 2.6). It asks every time and says whose key pays.
- Pictures, videos and sounds a connector sends back are kept in the teammate's `media/` folder and
  shown in the chat instead of being dropped.
- A reply can show a file from the teammate's folder. Videos show a frame, their length and their
  own shape, so a reel stands up. Save a copy keeps a hosted one before its link expires.
- Clicking a file opens pictures, videos and PDFs in Muster, not only text.

### A stronger harness

- Search and read earlier messages that have left the window, by exact words; `all_chats` also
  looks in the rooms the teammate is in. Short older history is kept whole when it fits.
- A call that keeps getting the same answer six times stops with a plain reason instead of
  spending the whole budget; calls differing only by digits get more room.
- An approval card waiting when Muster quits is still waiting at the next launch. Its yes is good
  for that same call only; a different call asks again.
- `ask_teammate` with `background: true` lets the teammate keep working while the asker goes on.
  The answer arrives later as a message; `stop_handoff` cancels it.
- Each teammate has a small scratchpad of its own notes and checklist items, kept across chats.
- A teammate can name a separate computer-use model in its settings. `enter_computer_mode(goal)`
  hands that screen brain one goal, with only the computer tools and the usual approvals.
- A saved routine can have a private loopback webhook: a POST runs it now with the body as
  untrusted context, without moving its next scheduled run.

## 0.1.0

The first public release.

### A crew on your Mac

- Teammates, each with a job, its own instructions and its own brain: Anthropic, OpenAI, xAI,
  DeepSeek, Gemini, OpenRouter, Mistral, Groq, Kimi or any OpenAI-compatible endpoint with your own
  key; your ChatGPT plan through Sign in with ChatGPT; OpenCode and Ollama on this Mac.
- Gemini plan through your Google AI subscription and the Antigravity CLI sign-in, in personal
  local builds. In chats and rooms it uses Muster's tools, the project folder and the teammate's
  connectors, with the usual approvals; with full access in a project it works with its own tools.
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
