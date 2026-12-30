# 0071. Tool-loop hooks, starter skills, and AI video connectors

Date: 2026-12-21
Status: Accepted

## Context

Muster's answer loop already has a repeat guard (ADR 0063), a post-edit check nudge (ADR 0033),
on-demand skills (ADR 0011), and deferred tools (ADR 0040). Two gaps remained for heavy coding and
AI video generation workflows:

1. **Runtime tool-loop ergonomics:** Coding teammates hit recurring friction (failed `edit_file`
   matches, noisy compiler progress logs crowding the inline window, failing project checks
   silencing the post-edit nudge, and projects using `swift test`, `go test`, `pnpm`/`bun`/`yarn`,
   or `pytest` going unrecognised). Adding prose for every edge case in the always-on system prompt
   burns tokens on every turn.
2. **Video & starter skill readiness:** Higgsfield was the only hosted video connector in the
   catalog, the Skills library shipped no built-in starter workflows for engineering or AI video
   production, and teammates created from templates did not bring reusable on-demand skills with
   them.

## Decision

1. **Deterministic tool-loop hooks (`ToolLoopHooks`) and noise trimming (`ToolOutput.cleanCommandOutput`):**
   - Inspect tool calls and outputs inside `AppModel+Answer` at zero always-on token cost.
   - Inject targeted, deduplicated `[Muster harness]` hints only when an actionable pattern occurs:
     mismatched `edit_file` calls, shell file-read anti-patterns, sandbox/PATH/compiler errors,
     and async media generation polling / expiring delivery URLs.
   - Strip ANSI sequences and collapse repetitive build-progress runs in `run_command` output while
     preserving all diagnostics and `[exit code: N]` markers.
   - Mark a project check as verified only when it exits cleanly (`[exit code: 0]`, not timed out).
   - Extend `ProjectCheck` to recognise `swift test` (when `Tests/` exists), `go test ./...`,
     `pnpm`/`bun`/`yarn` lockfiles, and `pytest` / `uv run pytest`.
2. **Cued memories (`remember` optional `cue`):**
   - Allow teammates to tag reusable lessons with an optional `cue` (`When <cue>: <fact>`) without
     changing the `state.json` schema.
3. **Built-in `SkillCatalog` and Code/Video `TeammateCatalog` templates:**
   - Ship six starter skills (`code-ship`, `code-review`, `debug-root-cause`, `video-production`,
     `video-ad-reels`, `harness-tune`) installable in one click from Library ▸ Skills and
     automatically attached by ready-made teammates (`Code Builder`, `Code Reviewer`, `Video
     Director`, `Ad & Reel Studio`).
4. **Hosted OAuth MCP connectors for Picsart, fal.ai, and Canva discoverability:**
   - Add Picsart (`https://api.picsart.com/gen-ai/mcp`) and fal.ai (`https://mcp.fal.ai/mcp`)
     alongside Higgsfield (`https://mcp.higgsfield.ai/mcp`) and Canva (`https://mcp.canva.com/mcp`)
     under Design connectors. Both new servers were verified to advertise OAuth 2.0
     protected-resource metadata, dynamic client registration, and PKCE (`S256`), matching Muster's
     browser sign-in flow with no manual keys to paste. Canva's summary also matches "canvas",
     decks, and social kits.
5. **Ready-made startup/studio crews, Custom Crew Builder, and upgraded chat rendering:**
   - Ship `CrewCatalog` (`Startup Core`, `Engineering & CI/CD`, `Marketing, Design & Video Studio`,
     `Code Review Crew`) and `AppModel.addCustomCrew` + `CustomCrewSheet` so users can launch full
     multi-model teams with their own Room, connectors, and starter skills in one click.
   - Expand `TeammateCatalog` with senior engineering, CI/CD, Canva design, CMO/growth, and
     storyboard/video specialists.
   - Upgrade chat rendering (`RichBlock.media`, `MediaRenderCard`, `CodeBlock`, `TableBlock`,
     `HTMLBlock`, `MessageBubble`): inline image & opt-in `AVPlayer` video render cards, live
     sandboxed SVG previews, per-line diff highlights with `+N -M` stats, zebra-striped tables
     with integrated copy footers, and refined bubble/callout framing.

## Consequences

- Coding and video teammates get tighter verification, cleaner build output, and async render
  discipline without growing the always-on prompt.
- Every external generation and command still respects Muster's existing approval fences (ADR 0006).
- Existing `state.json` files and tests remain fully compatible.
