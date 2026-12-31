# How Muster is built

A map for anyone about to change Muster: what lives where, how one answer runs, where data is
kept, and the traps worth knowing. For the conceptual walkthrough with diagrams (memory, zero-token
compaction, prompt caching, rooms, and cloud computers), see [how-it-works.md](how-it-works.md). The
rules are in [AGENTS.md](../AGENTS.md), the words in [GLOSSARY.md](../GLOSSARY.md), and the reasons
in [the ADRs](adr). This page says where to look.

## Targets

| Target | What it holds | Depends on |
|---|---|---|
| `MusterCore` | The domain, providers, storage, tools and `AppModel`. No SwiftUI. | Foundation, Network, Apple frameworks for Mac apps and speech |
| `MusterUI` | Every view, and `Theme.swift`, the only place for colors, type, sizes and curves. | `MusterCore` |
| `Muster` | Scenes, menus and the app delegate. Nothing else. | `MusterUI`, `MusterCore` |
| `MusterSnapshot` | Renders the real UI with `AppState.demo` to a PNG, for review. | `MusterUI`, `MusterCore` |
| `MusterServer` | The command line of Muster Server (ADR 0078). macOS and Linux. | `MusterCore` |
| `MusterCoreTests` | Swift Testing, against `MusterCore` only. Those that do not need a Mac run on Linux too. | `MusterCore` |
| `MusterServerTests` | The server: restarts, answers, copies, routines, jobs and secrets. macOS and Linux. | `MusterCore` |
| `MusterUITests` | Swift Testing, for what needs AppKit itself (Drive's own events). | `MusterCore`, `MusterUI` |

Imports run one way: the app knows the views, the views know the core, the core knows neither.
Anything that can be tested lives in the core, so a view only reads the model and calls it.

## AppModel: a core and its domains

`AppModel` (`@MainActor @Observable`) is what every window reads and calls. It is one class in
many files: `AppModel.swift` holds core state, `AppModel+Answer.swift` runs one teammate's answer
loop, `AppModel+ToolExecution.swift` handles tool calls and handoffs, and each other domain is an
extension in `AppModel+<Domain>.swift`.
Stored properties stay in `AppModel.swift`, because an extension cannot hold them; a member only
one domain uses is `private` to that domain's file.

**The core** (`AppModel.swift`): state and saving, the crew and brains, sending a message, cards
and approvals (`showCard`, `addCard`, `settle`, `requestApproval`), reactions and conversation
edits. The answer loop (`respond`) lives in `AppModel+Answer.swift`, and tool execution and
handoffs (`runTools`, `runTool`, `performTool`, `askTeammate`) live in
`AppModel+ToolExecution.swift`.

| File | Domain | ADRs |
|---|---|---|
| `AppModel+Instructions` | The person, the voice guide, and the instructions read before every answer | 0033 |
| `AppModel+Workspace` | File and command tools, saved output, git, what a teammate made | 0006, 0015, 0033 |
| `AppModel+Destinations` | Remote workspaces, where each teammate works, and what runs its workspace tools | 0075 |
| `AppModel+RemoteConnections` | Setting up the way in to a remote workspace: server, fingerprint and key | 0076 |
| `AppModel+RemoteSteps` | Connecting, and a teammate's steps in a remote workspace: shown, approved, taken once, asked about and put back | 0077 |
| `AppModel+Answer` | Builds prompts, streams replies, retries and continues a teammate's answer | 0014, 0033, 0037, 0039 |
| `AppModel+ToolExecution` | Orders tool calls, records their timeline spans, and runs teammate handoffs | 0004, 0006, 0040 |
| `AppModel+Context` | Each request measured against its brain's window; clearing and summarising | 0039 |
| `AppModel+Jobs` | Long work in the background | 0038 |
| `AppModel+Memory` | Teammate, room, and crew memories, plus recall from other chats | 0007, 0010 |
| `AppModel+Skills` | The skills library and a teammate's own skills | 0011 |
| `AppModel+Connectors` | Adding connectors, starting their servers, running their tools | 0009, 0016 |
| `AppModel+SigningIn` | Live model lists, provider clients, Sign in with ChatGPT, OAuth | 0013, 0020, 0034, 0044 |
| `AppModel+Rooms` | Who takes the floor, cache-warm room turns, room memory, local room compaction, and work taken on from a room | 0005, 0039 |
| `AppModel+Routines` | What a teammate repeats, and the tools that set it | 0008 |
| `AppModel+Heartbeat` | Check-ins, running routines when due, what is coming up | 0008 |
| `AppModel+CalendarFeed` | Routines served as a calendar on this Mac | 0047 |
| `AppModel+Drafts`, `+Mail` | Emails and messages the person sends, and the mailboxes they go from; choice cards and how a typed reply settles them | 0012 |
| `AppModel+ShipPR` | Ship requests: the card, settling it from a typed reply, and following its pull request on GitHub | |
| `AppModel+DataCards` | Tables, charts and documents in the chat | 0019 |
| `AppModel+Google` | The person's own Google client, its accounts and their apps | 0021, 0049 |
| `AppModel+MacApps` | Calendar, Reminders and Contacts through Apple's frameworks | 0017 |
| `AppModel+ComputerUse` | Looking at and operating other apps, a step at a time, plus desktop modes and availability | 0023, 0024, 0025, 0058 |
| `AppModel+Daytona`, `+DaytonaTools` | Daytona credentials, per-teammate cloud computers and approval-gated remote commands | 0051 |
| `AppModel+Pictures`, `ImageMaker` | `make_image`, and what connectors send as bytes, kept in `media/` | 0073 |
| `AppModel+Vault` | Logins, cards and addresses in the Keychain | 0026, 0031, 0035 |
| `AppModel+Calls` | Calls, voice notes, and the voice they are said in | 0018, 0042 |
| `AppModel+Live` | Persistent Live voice sessions, local app switching, voice interruptions and optional Realtime transport | 0042, 0058, 0060 |
| `AppModel+FullLive` | Opt-in Full Live / Drive: physical `CGEvent` Drive, ScreenCaptureKit/camera streams, kill-switch and local sound/gesture armed triggers | 0059, 0060, 0061 |
| `AppModel+ChatApps` | Telegram and Slack | 0029, 0030 |
| `AppModel+Sharing` | A teammate or the crew as a file, and the import preview | 0027, 0048 |
| `AppModel+Storage` | What Muster keeps on disk, clearing it, putting a file back | 0041 |
| `AppModel+Folders` | Headings in the sidebar | |

Plain types sit beside them, one subject a file: `Models.swift` (teammates, messages, the state),
`ChatProvider.swift` (one protocol for every brain, ADR 0002), `GeminiTools.swift` (Muster's tools
for Gemini plan, over a private loopback MCP server, ADR 0070), `Daytona.swift` (documented Daytona
control-plane and toolbox REST client), `Tools.swift` (the workspace fence), `Destination.swift` (this Mac or a remote workspace),
`WorkspaceExecutor.swift` (files, git and commands behind one interface), `DestinationPolicy.swift`
(what may run away from this Mac; every tool is in [destinations.md](destinations.md)),
`RemoteSession.swift` (an open connection: works steps out, takes them once and asks about them),
`RemoteConnection.swift` (the protocol a remote workspace speaks), `UnifiedDiff.swift` (a change shown whole), `OpenSSHTransport.swift` (reaching it
with macOS's `ssh`), `RemoteIdentity.swift` (its keys and address; the far side is `remote/`, and
[remote-workspaces.md](remote-workspaces.md) says how to set one up),
`Timeline.swift`, `ConversationHistory.swift` (finding messages that left the window),
`Scratchpad.swift` (a teammate's durable notes), `PendingApprovalRecord.swift` (an approval that
outlives a quit), `BackgroundHandoff.swift` (a teammate that keeps working after its asker's
turn), `ComputerUseModel.swift` (the screen brain a teammate can hand work to), `StorageReport.swift`, `CrewImport.swift`, `AppModel+BrainChoices.swift` (the models offered under a name),
`RoomAddress.swift` (who a message in a room is for, ADR 0005), and so on. Each starts with a line
saying what it is.

## The engine on Linux

`MusterCore` is one target everywhere. A framework of Apple's is used behind `#if os(macOS)`, and `Linux/Adapters.swift` has what
the engine gets instead: the same names, saying no. `Linux/Networking.swift` gives `URLSession` the streaming it lacks there.
A new use of an Apple framework outside a fence breaks the Linux build, which is how the line is kept.

Muster Server is in `Server/`: `MusterServer.swift` (starting, keeping connected, its owner's commands), `AppModel+Server.swift`
(runs, cards and restarts), `ServerJobs.swift`, `ServerRecord.swift` (what it saves, and the journal of what changed),
`ServerFile.swift` (opening, copies and restore), `ServerConfiguration.swift`, `ServerControl.swift` (the private socket and the log),
`UnixSocket.swift` and `DurableFile.swift`. How to run one is in [muster-server.md](muster-server.md).

## One answer

1. `send` adds the person's message and starts a run for the teammate. A message written while it
   works joins its next step instead (ADR 0014).
2. `respond` builds what the brain reads: the instructions (`systemPrompt`), the conversation, the
   standing plan, and the tools it may use. Rare tools are named but load on demand (ADR 0040).
3. Each step: make room if the request would not fit (ADR 0039), stream the brain's reply off the
   main actor and paint it in batches of at most one every 50 ms (`Coalesced`, ADR 0036, 0037), and count its tokens (Usage) and time
   (the answer's timeline, ADR 0046).
4. If the brain called tools, `runTools` runs them: consecutive reads together, anything that
   writes or asks alone and in order, handoffs to different teammates at the same time (ADR 0004).
   A tool that reaches outside shows a card and waits for the person's OK (`showCard`, ADR 0006).
5. Results go back to the brain and the loop repeats, up to a step limit that is said out loud,
   with one nudge to run the project's check after changing files (ADR 0033).
6. A failure that passes is tried again; one that does not moves to the backup brain, with a line
   saying so (ADR 0014).

## Where things are kept

| What | Where |
|---|---|
| Everything Muster Server keeps | `state.json` in its data folder, with runs, waiting steps, jobs and events in it (`ServerRecord`) |
| Teammates, chats, rooms, routines, settings, usage | `~/Library/Application Support/Muster/state.json` (`StateStore`), with a daily copy in `Backups/` |
| Keys, tokens, passwords, cards, address lines, the calendar feed's path | The Keychain, never `state.json` or logs: keys and tokens in one item, the vault's in one each (ADR 0072) |
| A teammate's own files and attachments | `Workspaces/<teammate id>/`, or the project folder the person picked |
| Daytona computer metadata | `state.json`; API keys stay in Keychain and short-lived toolbox tokens stay in memory |
| Long tool output for `read_output` | `Spill/<teammate id>/`, cleaned after a week |
| Earlier versions of changed files | `Checkpoints/<teammate id>/`, for Restore (ADR 0041) |
| Skills and installed helpers | `Skills/`, `Tools/` |
| Timelines, running jobs, live connector clients | Memory only, for this run |
| Where each chat was left scrolled (`scrollPlaces`) | Memory only, for this run |

Settings ▸ Storage shows all of it by size and clears what can go.

## Adding a tool

1. Describe it as a `ToolSpec` (name, one plain description, a JSON schema) next to its domain. Set
   `mayRunInParallel` only when calls cannot write or ask the person; the execution policy travels
   with the tool definition.
2. Offer it in `respond`, or add it to the rare tools if most answers never need it (ADR 0040).
3. Route its name in `performTool` to a function in the domain's file.
4. If it reaches outside the teammate's folder, it opens with `showCard(..., asking: true)` and
   returns `saidNo` (or its own refusal) when the person says no. It ends with `settle`.
5. Add it to [destinations.md](destinations.md). It is refused in a remote workspace unless
   `DestinationPolicy` allows it, and a test fails until it has a row.
6. Test it through `AppModel.offline` with a `ScriptedProvider` that calls it, as the tests do.

Daytona is an explicit remote-computer lane. `daytona_computer` never resolves a local Workspace
path; it can list, provision, run a remote command, or delete only computers assigned to the calling
teammate. Paid provisioning, remote commands and deletion each show an approval card. Mac approval
shows a catalog-based upper-bound estimate for the fixed reservation period, and creation disables
automatic renewal and schedules deletion after 24 hours. GPU provisioning stays unavailable until
Daytona publishes a supported create API.

## Traps

- **The running app is the bundle.** `swift build` does not change what the person sees; use
  `./scripts/dev.sh` while working, or `./scripts/bundle.sh`.
- **Snapshots do not hover.** Anything shown only under the pointer has to be forced on for a
  moment to be seen. The Settings window is a fixed 780 by 600; pass `--tall` (where a page
  supports it) to see a whole page.
- **Tests never leave the Mac.** A test that needs a key to be missing sets it before the model is
  built: the model reads its keys in the background as it starts, so a key changed afterwards
  races with that read, and a "no key" test once called the real OpenAI and crashed inside the live
  call. Tests build their model with `AppModel.offline` (`Tests/MusterCoreTests/Offline.swift`):
  any way out a test does not hand in (a brain, the web, sign-ins, Google, voices, Telegram,
  Slack, mail) fails the test and names where it was going, and connectors answer with no tools,
  since the demo crew's would otherwise really connect. `./scripts/test-offline.sh` runs the
  suite with no way off the Mac at all, for whatever does not go through it.
- **Nothing in the window moves by a SwiftUI clock.** A `TimelineView` tick or a `repeatForever`
  frame makes SwiftUI walk the whole window's display list on the main thread: one pair of
  blinking eyes cost a core. Continuous motion is a layer Core Animation moves (`FaceView`,
  `PulsingDots`, `ShimmerLabel`; ADR 0050). Measure animation with `--idle-bench --onscreen`,
  trusting only "window on screen"; offscreen, the window is not drawn and nothing shows.
- **A view that reads the model redraws with it.** A view whose `body` reads `model.state` watches
  every part of it, so it redraws as each word of a reply lands, whatever `.equatable()` says.
  Read through a narrow accessor (`agents`, `routine(_:)`, `messages(for:)`), or pass values in.
  A conversation row (`ConversationRow`, and in a room `RoomLine` and `PersonLine`) takes values
  and is `Equatable`, so rows that did not change are skipped while a reply streams. The environment carries values compared by their
  owner (`ReplyAction`, `ConversationScroller`), never closures: SwiftUI cannot compare a
  closure, and a new one each redraw invalidates every reader. Count `body` evaluations to check
  a change like this; CPU percentages swing between runs.
- **Saves land a moment later.** `save()` hands the state to `StateWriter`, which writes it a
  quarter of a second later off the main thread. A test that reads the file, or opens a second
  `AppModel` on the same store, calls `flushSave()` first; otherwise it passes or fails by timing
  (in parallel runs it can pass by luck: `--no-parallel` shows it).
- **zsh does not split variables**: run MusterSnapshot once per flag set, never in a loop over
  argument strings.

## Decisions by subject

- **Foundations**: 0001 clean room, 0002 one provider protocol, 0003 window chrome.
- **How teammates work together**: 0004 handoffs, 0005 rooms, 0028 chains, 0022 reactions and
  replies, 0045 mentions of the person.
- **The harness**: 0014 turns that survive hiccups, 0033 plans and checks, 0038 jobs, 0039 context,
  0040 rare tools, 0041 undo, 0046 timeline, 0062 searching earlier messages, 0063 the loop
  guard, 0064 approvals that outlive a quit, 0065 background handoffs, 0066 searching the rooms
  a teammate is in, 0067 scratchpads, 0068 the computer-use model, 0069 routine webhooks, 0072 the shared Keychain item, 0073 pictures.
- **Fences**: 0006 sandbox and approvals, 0075 where a step acts, 0076 the way to a remote workspace, 0077 steps there, 0078 Muster Server, 0024 each step in another app asks, 0025 the person takes
  over for secrets, 0026, 0031 and 0035 the vault.
- **Brains**: 0020 ChatGPT plan, 0034 the person's own coding agents, 0043 plans and balances, 0044
  Codex, 0070 Gemini plan through Antigravity CLI.
- **Reaching out**: 0009, 0013 and 0016 connectors, 0017 Mac apps, 0021 and 0049 Google, 0023, 0058 and 0059 computer use,
  0029 Telegram, 0030 Slack, 0012 drafts, 0051 Daytona cloud computers.
- **Memory and time**: 0007 memory, 0010 recall, 0008 routines, 0047 routines in Calendar.
- **In the chat**: 0019 data cards, 0018 voice notes, 0042 calls, 0060 Live, 0061 Full Live / Drive, 0036 and 0037 streaming, 0050
  motion.
- **Teammates as things**: 0011 skills and templates, 0015 project folders, 0027 a teammate as a
  file, 0032 imported characters, 0048 bringing a crew.
