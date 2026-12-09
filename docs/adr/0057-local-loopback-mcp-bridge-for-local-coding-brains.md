# Local loopback MCP bridge for local coding brains

Teammates backed by Claude Code, Codex, or OpenCode in full-access project mode (`.ownTools`,
ADR 0034) use their own native coding tools directly in the project folder. Previously, that left
them cut off from the rest of Muster: they could not hand off to teammates on other models, save
shared memories, post updates into rooms, or request approval-gated Daytona cloud computers.

**One loopback MCP server per session.** `MusterMCPBridge` listens strictly on `127.0.0.1` on an
ephemeral port (`NWListener`), speaking Streamable HTTP MCP (JSON-RPC 2.0) over `POST /mcp/<agentID>`.

**Per-session secret in memory.** At startup, the bridge generates a random 256-bit bearer token via
`SecRandomCopyBytes` and checks every request in constant time. The token never lands in
`state.json`, Keychain, or logs. For Codex and OpenCode it travels in the subprocess environment;
for Claude Code it is written to a `0600` temp config file deleted as soon as the process exits.

**Every Muster fence stays intact.** Bridge tool calls (`muster_ask_teammate`, `muster_remember`,
`muster_list_memories`, `muster_list_crew`, `muster_post_in_room`, `muster_daytona_computer`) route
through `AppModel`'s own handlers on `@MainActor`, so handoff depth limits, room membership checks,
and Daytona approval cards apply identically to local CLIs.
