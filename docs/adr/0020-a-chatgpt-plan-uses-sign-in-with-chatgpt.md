# A ChatGPT plan is reached through Sign in with ChatGPT

A teammate should be able to run on a plan the person already pays for. Two shortcuts looked
plausible and both are out.

**Not the Claude command-line tool.** Anthropic's Claude Code legal page says a third-party
developer may not offer Claude sign-in, and may not route requests through a Free, Pro, Max or
Ultra plan. The consumer terms also disallow automated access except through an API key or an
explicit permission. Spawning `claude -p` from Muster would be that routing. Claude stays on the
person's own API key.

**Not `codex exec` either.** OpenAI documents that command for the person's own scripts, and the
ChatGPT plan terms forbid using the plan to power a third-party service. Muster is that service.

**Sign in with ChatGPT is the documented door** for an open-source or local app
(`developers.openai.com/siwc/token-sharing-open-source`). The person signs in in the system
browser. Muster never sees a password. The first registration uses `client_id=dynamic_agent_client`
and a stable host id; later sign-ins reuse the issued client id. Tokens go to the Keychain. Each
request is `POST https://api.openai.com/v1/responses` with the access token, `store: false` and
`stream: true`, and only a model the signed-in account lists. A missing
`chatgpt.tokens.use.direct` scope means the plan is not granted, so inference does not run.

The same page limits that route: no system-role items, a fixed set of omitted fields, and tools
only as namespaced functions or `additional_tools`. That tool shape is the part still to build.

Claude Code as a brain for the owner's personal use is decided in ADR 0034.

**Update (2026-11-09).** The plan's models are read from the same sign-in: `GET /v1/models` with
the plan's token, so the picker offers what the plan actually has. Muster also carries the OpenAI
names it knows (GPT-6 Luna, GPT-6 Astra, GPT-6.1 Luna and Terra, GPT-5.6 Luna and Terra, GPT-5
Mini); a name the account does not have stays in the list, disabled and explained, and a request
that still reaches one says to pick another or use an API key.
