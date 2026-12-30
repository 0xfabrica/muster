# Gemini plan is a brain through Antigravity CLI

ADR 0044 left Gemini CLI as the next local brain. Google stopped serving individual Google AI
Pro and Ultra accounts through Gemini CLI on 18 June 2026 and moved those accounts to the
Antigravity CLI (`agy`). Muster therefore makes the person's Gemini plan a local brain through
`agy`, signed in with their Google account. Muster holds no Google sign-in and no API key.

**How a turn with no tools runs.** `agy --output-format stream-json --disable-slash-commands --settings
<deny-all> -p <prompt>` starts in an empty folder, as the other local brains do. The one-run
settings deny every documented Antigravity tool namespace (files, URLs, terminal commands and
MCP); a deny rule wins over any allow rule saved in the person's settings. `--model` is passed only when the person chose a model,
so an empty selection uses the account's default. `agy models` supplies the signed-in catalog.

**Muster's tools reach it through a private MCP server.** Chats and rooms offer Gemini plan the same
tools as an API brain: the project folder, connectors, handoffs. Antigravity takes outside tools only
over MCP, so each answer starts a server on 127.0.0.1 with its own random token (`GeminiTools.swift`)
and describes it in a workspace plugin inside the run's temporary folder, readable by the person only
and deleted with the run. The person's own Antigravity configuration is never written.

- A call leaves the provider as an ordinary `.toolCall`, so Muster's loops run it: the same fences,
  approval cards, limits and connectors (ADR 0006). The server runs nothing itself.
- The CLI waits for the result while a card waits for the person, and the same process goes on with
  it. Starting again costs the plan the CLI's whole prompt (about 26,000 tokens), so that happens
  only when the conversation changed in another way: the person wrote meanwhile, tools were loaded,
  or the context was compacted.
- Its own tools stay denied. The blanket `mcp(*)` rule would deny Muster too, so the run allows only
  Muster's server, denies by name every other one the person has, and sets `toolPermission` to
  `request-review`: under "always proceed" an unlisted server would open without asking.
- It calls one tool at a time and speaks after the result, so a room answers its `react`,
  `remember`, `voice_note` and `work_on_it` calls instead of ending the message there.

**Full access is the deliberate exception.** A full-access teammate with a project runs there
with `--dangerously-skip-permissions` and its own tools, like Codex (ADR 0034, ADR 0044). Muster's tools and connectors are not offered in that mode. Its headless interface takes text only,
so Gemini plan says it cannot see pictures rather than silently dropping them.

**Sign-in and builds.** Settings ▸ Brains ▸ Gemini plan runs the CLI's own `agy login` from a
Sign in button, opening Google's browser flow; it shows who is connected (from `agy login
--status`), not the token or the person's password. The CLI keeps the session, and Muster never
reads or stores it. It then lists the account's models with `agy models`. A missing CLI shows
where to install it; an older CLI that lacks `login` says to update it. Because this is a
consumer-plan CLI, Gemini plan is offered only in builds made with
`MUSTER_PERSONAL_CLI_BRAINS`, beside Claude Code and Codex. The public build keeps only
OpenCode.
