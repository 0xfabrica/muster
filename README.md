<p align="center">
  <img src="Resources/AppIcon-1024.png" width="128" height="128" alt="Muster's icon: three teammates peeking up from the bottom of the tile">
</p>

<h1 align="center">Muster</h1>

<p align="center">
  <b>A crew of AI teammates that live on your Mac.</b><br>
  Each on its own brain. They hand work to each other, edit your code, send your email,<br>
  and ask before anything leaves the Mac.
</p>

<p align="center">
  <a href="https://github.com/0xfabrica/muster/actions/workflows/ci.yml"><img src="https://github.com/0xfabrica/muster/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT license"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple" alt="macOS 14 or later">
  <img src="https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white" alt="Swift 6.2">
</p>

<p align="center">
  <a href="https://github.com/0xfabrica/muster/releases/latest"><b>Download for Mac</b></a> ·
  <a href="#build-from-source">Build from source</a> ·
  <a href="docs/how-it-works.md">How it works</a> ·
  <a href="CONTRIBUTING.md">Contribute</a>
</p>

## New in source builds · Live & Drive

Talk to a teammate while you work on your Mac. When you need quiet, mute the mic and type
your next instruction in Live. You can remove a queued request before the teammate starts it.

With Drive enabled for the session, you can pause pointer control, take over, and resume when
you're ready. Press **Esc twice** or **⌘⇧.** for an emergency stop. Typing an instruction
never approves a pending card.

[Build from source](#build-from-source) to try Live & Drive. The 0.1.0 download predates these controls.

## Muster in action

https://github.com/user-attachments/assets/9961b0f9-9876-447d-a58e-c6c871666c64

![Fleet edits Retry.swift in a real project: a search, the diff, the git diff and a short report](docs/screenshots/code.png)

Each teammate has a job, its own instructions and the brain that suits it: Opus to lead, GPT on your
codebase, Grok on bookings, DeepSeek on the markets memo. Open source, native SwiftUI, local first.

> To *muster* is to gather a crew; to *pass muster* is to be good enough for the job.

> [!NOTE]
> Muster is early (0.1): expect rough edges, and tell us about them in
> [Issues](https://github.com/0xfabrica/muster/issues). Bug reports and pull requests are welcome.

## Highlights

### It works on your code

Point a teammate at a project folder. It searches, reads and edits with exact-text edits (every
card shows the diff and can be restored), reads git status, diff and log, follows the project's own
`AGENTS.md`, and runs the project's checks before it calls the work done. Commands wait for your
**Run** and run sandboxed (or, by your choice, with full access); a dev server or a slow build runs as a background job you can watch and stop. Bring your own API keys,
sign in with your ChatGPT plan, or run local models with Ollama and OpenCode.

<p>
  <img src="docs/screenshots/commit.png" width="49%" alt="Fleet asks before committing its change: git add and git commit, with Deny and Run">
  <img src="docs/screenshots/jobs.png" width="49%" alt="Tests pass, and the dev server keeps running in the background with a live clock and Stop">
</p>

### Email that goes out when you say so

Ask for an email and it arrives as a card: edit To, Cc, Subject and text in place. Add your
mailbox once (the password stays in the Keychain) and **Send** (⌘↩) sends it from there; without
one, open it in Mail or copy it. Gmail, Calendar, Drive, Docs and Sheets work through your own
Google Cloud client, one account or several.

![Inbox's email to a customer, sent from the person's own mailbox after their click](docs/screenshots/email.png)

### A crew, not one chat

Put teammates in a room and they pass the floor by @mention, each on its own brain, and stop when
a decision is yours. Attach a repository or paste a GitHub Pull Request URL to run parallel
multi-model code reviews, and jump anywhere across the crew with `⌘K`. In a one-to-one chat, a
teammate asks another for help and gets the answer from *its* model and memory. It can also ask in
the background (`background: true`): the other teammate keeps working, the answer comes back later
as a message, and `stop_handoff` cancels it.

![A room: Lead on Opus, Rentals on Grok and Fleet on GPT plan an offsite](docs/screenshots/room.png)

### Your tools, fenced

GitHub, Notion, Linear, Stripe, Supabase, Sentry, Vercel, Figma and more connect with a sign-in in
your browser or a token, or bring any MCP server. Switch each on per teammate; reads can be
trusted, and anything that writes or sends waits for your yes.

![The library: connectors added, apps on this Mac, and more to connect](docs/screenshots/connectors.png)

### See where the time went

The latest answers keep their timeline: each brain call (fainter until its first word), tool, handoff and
wait for your OK as a bar, the slowest in amber, with its tokens. Settings ▸ Usage shows every
token by teammate, brain and kind of work.

<p align="center">
  <img src="docs/screenshots/timeline.png" width="62%" alt="How an answer went: three brain calls, one tool, a handoff to Fleet, the slowest in amber">
</p>

## Everything else

- **Brains:** Anthropic (native `/v1/messages` with Prompt Caching), OpenAI, xAI, DeepSeek, Gemini,
  OpenRouter, Mistral, Groq, Kimi or any OpenAI-compatible endpoint, with keys in the Keychain and
  live model detection; a ChatGPT plan through a browser sign-in (`Sign in with ChatGPT`) with
  automatic tier/model discovery; OpenCode and Ollama on this Mac.
- **Context as a budget (zero-token compaction):** every request is measured against its brain's
  window with cache-aligned sliding windows; old tool results are pruned locally (microcompaction)
  and older messages fold into a local structured summary (`/compact`, 0 LLM tokens) while keeping
  the full thread visible on screen.
- **Older messages stay reachable:** when the window would drop them, `search_history` and
  `read_history` look earlier messages up (also across the rooms the teammate is in) and material
  that still fits a small share of the window is kept whole. Six identical calls with the same
  answer stop an answer with a plain reason instead of wasting its budget.
- **Waiting approvals survive a quit:** a card that was waiting is still waiting after Muster
  relaunches. Its one-time yes is for that exact call; a different call asks its own card.
- **Undo for files:** before a teammate writes or edits a file, Muster keeps the earlier version;
  Restore and Undo sit on the card.
- **Plans, choices & Ship PR cards:** a long job becomes a plan card ticked off as it goes;
  teammates ask with clickable **Choice** cards (with `Other…` and typed-reply auto-settle) and
  **Ship request** cards that track live GitHub PR merge status.
- **Quick Ask (`⌥Space`):** send a line to any teammate or room from anywhere on your Mac without
  switching windows.
- **Memory and recall:** teammates keep private facts, **rooms keep shared room memories**, and
  **Whole crew** memories travel everywhere — all preserved intact when you clear a conversation.
- **Scratchpad:** each teammate has a small durable list of its own notes and checklist items
  (`scratchpad_*` tools), kept across chats and kept in front of it when it is not empty.
- **Routines:** "every weekday at 8, summarise the bookings", shown in Calendar if you like. A
  saved routine can also have a private local **webhook** that runs it now from a POST.
- **Skills:** any Agent Skills folder, or the ones already in `~/.claude/skills`.
- **Connectors:** hosted OAuth MCP connectors (GitHub, Linear, Notion, Stripe, Supabase, Firecrawl,
  Vercel, Figma and more) plus any local or remote MCP server.
- **On the Mac:** Calendar, Reminders and Contacts; other apps through computer use, one approved
  step at a time; logins kept in the Keychain and typed in for you, never shown to the model. A
  teammate can name a **computer-use model** for screen work; `enter_computer_mode(goal)` hands
  it one goal with only the computer tools.
- **Voice:** voice notes and calls in the Mac's voice, or OpenAI's or ElevenLabs' if you pick one.
- **Cloud computers:** give individual teammates their own Daytona Linux or macOS cloud sandbox,
  separate from local Workspaces, with approval cards for every create, command and delete.
- **From your phone:** Telegram and Slack reach the crew while Muster is open; anything that needs
  your OK still waits for your approval on the Mac.
- **Bring your crew:** import teammates from Markdown agents or a crew file; export the whole crew
  to another Mac.
- **Storage:** what Muster keeps, by part and by teammate, with Clear for what can go.

See **[docs/how-it-works.md](docs/how-it-works.md)** for a visual walkthrough (with diagrams) of
memory scopes, zero-token local compaction, prompt caching, rooms, and cloud sandboxes. The words
used here are defined in [GLOSSARY.md](GLOSSARY.md); the decisions behind the code are in
[docs/adr](docs/adr); what comes next is in [docs/ROADMAP.md](docs/ROADMAP.md). Connector marks
belong to their owners and only identify the service; see [docs/brands.md](docs/brands.md).

## Get started

### 1. Get it running

**Download:** the app for Apple silicon Macs (macOS 14 or later) is on the
[latest release](https://github.com/0xfabrica/muster/releases/latest). Open the DMG and drag
Muster to Applications.

Muster is signed but not notarized by Apple (that needs a paid developer account), so the first
time you open it macOS says it cannot verify the app. To open it anyway:

- **macOS 15 or later:** open Muster once and close the warning, then go to System Settings ▸
  Privacy & Security, scroll to *"Muster" was blocked*, and click **Open Anyway**.
- **macOS 14:** Control-click Muster in Applications, choose **Open**, then **Open** again.

You do this once for each version you download. Your keys and settings carry over between
versions. If you would rather not trust a download, the release notes list the DMG's SHA-256, and
building from source below gives you the same app.

<a id="build-from-source"></a>**Build from source:** you need an Apple silicon Mac on macOS 14 or
later and Swift 6.2 or later (the `@concurrent` helpers need it). The Command Line Tools are enough (`xcode-select --install`); Xcode is optional.
(The scripts build arm64 only; see [docs/releasing.md](docs/releasing.md).)

```sh
git clone https://github.com/0xfabrica/muster.git
cd muster
./scripts/bundle.sh && open build/Muster.app   # build the app and open it; the first run also
                                               # makes a local signing identity; the Keychain asks
                                               # for your password once per build, not once per key
```

### 2. Give the crew a brain

Open Settings (⌘,) ▸ Brains and either:

- paste an API key for any provider in the list (Anthropic, OpenAI, xAI, DeepSeek, Gemini,
  OpenRouter, Mistral, Groq, Kimi). The key is checked at once and kept in your Keychain; or
- sign in with your ChatGPT plan in the browser (`Sign in with ChatGPT`), or run local models with
  Ollama or OpenCode already on this Mac.

Then message your Lead. Library (⇧⌘K, under search in the sidebar) adds connectors, skills and
ready-made teammates.

### 3. Work on Muster

```sh
./scripts/dev.sh                               # rebuilds and reopens the app on every save
./scripts/test.sh                              # the tests (no Xcode needed)
./scripts/test-offline.sh                      # the same, with every way off the Mac cut
swift run MusterSnapshot build/snapshots/out.png --dark  # render the real UI with the demo crew
```

Before you change anything, read [AGENTS.md](AGENTS.md): where code lives, the commands, the product
rules, and the clean-room rule (ideas from other products are welcome, their code, names and art
are not). How the code fits together is in [docs/architecture.md](docs/architecture.md),
names in [GLOSSARY.md](GLOSSARY.md), decisions in [docs/adr](docs/adr), and what comes next in
[docs/ROADMAP.md](docs/ROADMAP.md).

A change is ready when it builds without warnings, `./scripts/test.sh` passes, and, for anything
you can see, snapshots look right in light and dark. [CONTRIBUTING.md](CONTRIBUTING.md) has the
rest; what changed in each release is in [CHANGELOG.md](CHANGELOG.md).

Shipping a build to other Macs as a DMG: [docs/releasing.md](docs/releasing.md).

## Security and privacy

Muster runs on your Mac and keeps your data there. Provider keys and connector secrets live in the
Keychain, never in `state.json`; diagnostic messages are redacted and kept private in the system
log. There is no telemetry: Muster talks to the providers,
connectors and addresses you set up, and checks `registry.npmjs.org` for newer versions of the local
coding tools it finds installed (nothing about you is sent). While a chat with a pending pull-request
card is open, it asks GitHub whether that PR was merged or closed (through your `gh` sign-in when
`gh` is installed, otherwise the public API), at most every two minutes per card. Web pages a teammate reads can carry
instructions, so anything Muster itself sends, posts or changes still asks first — a teammate in
full access is the deliberate exception, because its commands run with your permissions
and its connectors run without asking. To report
a vulnerability, see [SECURITY.md](SECURITY.md).

## License

MIT. See [LICENSE](LICENSE), and [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md) for the licences
of the brand marks it includes.
