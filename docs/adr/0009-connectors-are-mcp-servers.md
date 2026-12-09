# Connectors are MCP servers, reached with our own small client

A connector is one Model Context Protocol server: a command Muster runs on the Mac (stdio) or an
https address it posts to (Streamable HTTP). We speak JSON-RPC ourselves in `MCP.swift` — the
`initialize` handshake, `tools/list` and `tools/call`, nothing more. There is one client per
connector, shared by every teammate allowed to use it, started the first time a turn needs it and
stopped when the app quits. A failed connection is reported once in Settings and again to the model
inside the next turn; it never stops the turn.

**Tools look like every other tool.** The server's tools join `list_files`, `remember` and the rest
in the same chat completions request, named `<connector>__<tool>` and cut to the 64 characters
providers accept. That keeps the mixed-crew design: no connector needs its own agent loop, and any
provider that can call functions can use a connector.

**Approvals do not change.** A connector tool that reaches a service is exactly the kind of tool
ADR 0006 fences. Every call shows the usual card with Allow/Deny; the card says which app, which tool
and with which arguments. A tool the server marks `readOnlyHint: true` may be trusted per teammate
and per connector, the same way `trustsWeb` trusts a teammate's web reads. Anything that writes,
sends, pays or deletes always asks, even when the teammate is trusted, and a tool the server marks
`destructiveHint: true` asks even if it also claims to be read-only. A denied call answers the model
with a plain no, as commands do.

**Values stay in the Keychain.** A connector stores only the names of the environment variables and
headers it needs (`state.json` holds commands, addresses and names); the values go to the Keychain
under `connector.<id>.<kind>.<name>` and are deleted with the connector.

**No OAuth yet** (superseded by ADR 0013, which adds sign-in). The first version connects servers that take a token or no account: GitHub's
hosted server, Notion's local server, Slack's community server, Files, Playwright and Shopify, plus
any custom command or address. Hosted servers that require a browser sign-in (Slack's hosted
server, Notion's hosted server, Google Workspace, Meta Ads) wait for a later ADR that adds OAuth 2.1
with PKCE, dynamic client registration and a localhost callback. We did not want to half-build that
flow and leave connectors that cannot finish connecting.

**Limits.** A server answers at most 250 tools (20 pages of `tools/list`), tool output is cut at
12,000 characters before it reaches the model, and each request has a timeout: 30 s for the
handshake, 30 s per `tools/list` page, 120 s for a call. Servers that send requests of their own get
either the empty result `ping` expects or a "not supported" answer (sampling, roots, elicitation),
because a teammate has no UI to answer those mid-turn.

**Rooms do not get connectors.** Rooms still run without tools; a teammate that needs an app asks for
work in a one-to-one chat, where the approval card is unambiguous. Routines run through the normal
harness, so a connector works there too.

Added once for the crew, switched on per teammate: the editor of a connector lists the crew with a
switch each, and a teammate's editor has the same switch plus read-only trust. That keeps each
teammate's tool list short, which matters for both the model's choices and the approvals.

The catalog is data, not code: `ConnectorCatalog.templates` names each server's command or address
and the values it needs. Adding a server is one entry, and the person can always add a custom one.
These are public servers and public packages; nothing from `teardown/` is involved.
