# Muster: agent guide

Shared rules for Claude, Codex and any other agent working here.

## Clean room (non-negotiable)

Muster reimplements ideas seen in other products, never their code.

- `teardown/` holds research and stays out of git: it names other products and their internals, and
  a public repository should not carry that. Never copy, paste, translate or paraphrase code from
  it into `Sources/`.
- Do not use other products' private APIs, assets, sounds, avatars, names or logos.
- Models are reached only through public, documented APIs with the user's own key, or locally.

## Layout

- `Sources/MusterCore`: domain, providers, storage and `AppModel`. No SwiftUI; everything
  testable lives here. `AppModel.swift` holds core state, crew, brains, cards and approvals;
  `AppModel+Answer.swift` runs a teammate's answer loop, and tool execution and handoffs live in
  `AppModel+ToolExecution.swift`. Daytona's REST client is `Daytona.swift`; its Keychain and
  approval-gated tool behavior live in `AppModel+Daytona*.swift`. Each other domain is an extension
  in `AppModel+<Domain>.swift`.
- `Sources/MusterUI`: every view, plus `Theme.swift`, the only place colors, type, sizes and
  curves are defined. Keep logic out of views.
- `Sources/Muster`: scenes, menus and the app delegate. Nothing else.
- `Sources/MusterSnapshot`: renders the real UI with `AppState.demo` to PNG.
- `Tests/MusterCoreTests`: Swift Testing. `LiveProviderTests` only runs with `MUSTER_LIVE_URL`.
- `Sources/MusterCore/Server` and `Sources/MusterServer`: Muster Server, the same engine kept going on Linux (ADR 0078).
  Never a second answer loop, and nothing that runs on the server itself.
- The engine builds on Linux: use an Apple framework only behind `#if os(macOS)`, with what the rest get in
  `Sources/MusterCore/Linux`. A test about something only a Mac has is marked `.needsAMac`.
- `Tests/MusterServerTests`: the server, on macOS and Linux.
- `Tests/MusterUITests`: only what needs AppKit itself. SwiftPM runs it apart and prints its own
  `Test run` line, so check both.
- `GLOSSARY.md` names things; `docs/adr/` records the decisions that would surprise a reader.
  Use the glossary's words in code, issues and tests; when a change conflicts with an ADR, say so
  and update the ADR rather than overriding it silently.
- `docs/architecture.md` maps the code: what each file holds, how one answer runs, where data is
  kept, how to add a tool, and the known traps.

## Commands

- Build: `swift build`
- Test: `./scripts/test.sh` (adds the Swift Testing paths the Command Line Tools leave out)
- Tests stay on the Mac: build models with `AppModel.offline`; `./scripts/test-offline.sh` runs the
  suite with every way off the Mac cut, and `--no-parallel` shows tests that pass by timing.
  CI runs `./scripts/test-shards.sh`: the same suite, split between three processes.
- Linux: `./scripts/test-linux.sh` in a Linux with Swift 6.4 (CI's image is `swift:6.4-noble`). The real images:
  `scripts/server-lab.py build` and `test`, on a Linux to throw away (`--vm` names a colima profile made for it).
- Release: `VERSION=x.y.z ./scripts/release.sh` (a DMG; notarized only with a Developer ID; see
  `docs/releasing.md`).
- App bundle: `./scripts/bundle.sh`. The running app is this bundle: `swift build` alone does
  not change what the person sees.
- Live app: `./scripts/dev.sh` rebuilds the bundle (debug) and reopens it on every change in
  `Sources/` or `Resources/`.
- Look at the UI: `swift run MusterSnapshot build/snapshots/x.png [--dark] [--size 1180x760]
  [--agent N] [--room [--room-memory]] [--fresh] [--working] [--thinking] [--streaming] [--approval] [--commit] [--no-keys] [--editor] [--room-editor]
  [--memory] [--routines [--calendar]] [--routine-editor [--webhook]] [--routine-run] [--settings] [--voice] [--mac-apps] [--mac-card] [--data] [--google [--accounts]] [--tall] [--connectors] [--connector-editor [--connector N]]
  [--library connectors|skills|teammates [--template id]] [--library-page connectors|skills|teammates] [--profile] [--panel [--panel-settings|--panel-computer]] [--draft "text"] [--reply] [--plan] [--jobs] [--context] [--restore] [--commands] [--call] [--computer] [--hand-over] [--vault [--cards|--addresses]] [--login] [--hold] [--outcome] [--attention] [--palette [--palette-query "text"]] [--chat-apps] [--plus-menu] [--mention-card] [--update-notice] [--mail [--sent-draft]] [--mail-settings] [--x-settings] [--daytona-settings] [--remote disconnected|connected|approval|command|search|failed|recovered|undecided [--panel --panel-computer]] [--remote-settings] [--usage] [--storage] [--crew-import [--formats]] [--timeline] [--photo path] [--project path]
  [--gallery] [--icon] [--menu-bar] [--island [--approval|--quiet]] [--ship-pr] [--quick-ask] [--picture path] [--media] [--studio folder [--approval]] [--html] [--table] [--linked-table] [--table-reader [--table-query "text"]] [--chat-identity [--brain-query "text"]] [--tools [--open]] [--file] [--pinned] [--exchange] [--post-drafts] [--stream-bench [--bench-words N] [--no-window]] [--scroll-bench [--views]] [--long N] [--idle-bench] [--touch-bench] [--onscreen]`.
  Needs no screen-recording permission. One flag set per run: zsh does not split variables, so
  do not loop over argument strings.

A change is done when it builds without warnings and the tests pass. A UI change is done when
you have looked at snapshots in light and dark, and in the states it touches; its pull request
shows the same state before and after, at the same size and theme (after alone is not enough). Refresh
`docs/screenshots/` with `./scripts/screenshots.sh` when the main window changes.

## Product rules

- Minimal and native: system font, SF Symbols, warm neutrals, color only on avatars and status.
- Every value comes from `Theme`. Press feedback is `PressableStyle` (0.96). Springs are
  critically damped. Respect Reduce Motion.
- Nested rounded shapes are concentric (outer radius = inner radius + gap).
- Nothing moves when it changes state: reserve space for spinners, status lines and errors.
- Everything clickable says so before the click: the pointing hand (`.clickable()`) and a hover
  change (a fill, a brighter color, or an underline for text links, `TextLinkStyle`). Rows in a
  menu-like list highlight in the system accent color on hover, as macOS menus do. A control that
  looks like plain text is a bug.
- Interface words follow `GLOSSARY.md`: teammate, lead, brain, handoff, room; never bot or assistant.
- Teammates are characters (`AgentAvatar`): never replace them with photos, emoji or SF Symbols.
- Handoffs go through `ask_teammate` only (see `docs/adr/0004-handoffs-as-a-tool.md`). Keep the depth
  and round limits.
- Rooms pass the floor by @mention (see `docs/adr/0005-rooms-take-turns-by-mention.md`). Keep the
  turn limits.
- Tools stay fenced (see `docs/adr/0006-workspace-sandbox-and-approvals.md`): files inside the
  teammate's folder, commands under the sandbox profile and approved, web reads approved unless
  trusted. Full access is the one deliberate exception: no card and no command profile, per
  teammate, and its own connectors run without a card unless a tool is marked destructive. Never add a tool that reaches outside without an approval card.
- Tests that run commands need a sandbox they can use: Muster applies its own when it can, inside
  another sandbox its commands run under the outer one, and when `sandbox-exec` is gone a fenced
  command is refused instead of running unfenced. Building the package inside another sandbox still
  needs SwiftPM's own sandbox off (`--disable-sandbox`); the tests themselves need no flag.
- Muster's own actions that leave the Mac (send, pay, post, delete) need the user's approval in the
  chat; a full-access command is the deliberate exception, by the person's choice.
- Secrets go to the Keychain, never to `state.json` or logs.
- In a remote workspace every step asks on its own card, runs once, and never falls back to this Mac
  (ADR 0075, 0077). Allow another tool there only in `DestinationPolicy`, with its row in
  `docs/destinations.md`.
- On Muster Server, what was promised is on disk before anyone hears of it, a step is never sent twice, and what nobody can
  know stops and waits for its owner (ADR 0078).
- Daytona cloud computers are separate from local Workspaces and belong to one teammate. Every
  create, remote command and delete asks in chat; include the cost/runtime and Mac reservation
  terms before creating. Keep short-lived access tokens in memory and turn Mac auto-renewal off.

## Skills

The repository ships no agent skills; install the ones you want for yourself (they are
gitignored). These suit the work here: `mattpocock/skills` (domain-modeling, tdd, prototype),
`emilkowalski/skills` (`write-swift`), `AvdLee`'s `swiftui-expert-skill` and `swift-concurrency`
(ignore the Liquid Glass advice unless asked), and `Dimillian/skills` (`swiftui-performance-audit`,
`swiftui-view-refactor`). Issues and plans live in GitHub Issues; the words are in `GLOSSARY.md`
and the decisions in `docs/adr/`.
