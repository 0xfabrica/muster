# How Muster Works

Muster is a local-first macOS app where you run a small **crew** of AI teammates — each with its own
role, instructions, workspace, and brain. This guide explains the mechanics behind the app: how
teammates collaborate, how memory and recall work, why compaction costs **zero LLM tokens**, how
prompt caching stays hot, and how local sandboxes and Daytona cloud computers stay fenced.

For exact terminology see [GLOSSARY.md](../GLOSSARY.md). For the code map see
[architecture.md](architecture.md). For individual design decisions see [docs/adr](adr).

---

## 1. The Crew Model: Teammates, Handoffs, and Rooms

Instead of one giant catch-all thread, Muster splits work across specialists — each running on the
model that fits its job (for example: Claude Opus to lead, GPT on code, Grok on operations,
DeepSeek or a local brain for quick checks).

```mermaid
flowchart LR
    You["You (Main Window or Quick Ask ⌥Space)"] --> Lead["Lead Teammate (Brain A)"]
    You --> Room["Room (Shared Thread)"]

    Lead -- "ask_teammate (handoff)" --> Dev["Code Teammate (Brain B)"]
    Lead -- "ask_teammate (handoff)" --> Ops["Ops Teammate (Brain C)"]

    Dev -- "reply + outcome" --> Lead
    Ops -- "reply + outcome" --> Lead

    Room -- "@mention or everyone" --> Dev
    Room -- "@mention or everyone" --> Ops
    Room -- "work_on_it" --> Dev
    Dev -- "post_in_room" --> Room
```

- **One-to-one chats and handoffs (ADR 0004):** Any teammate can delegate a subtask to another via
  `ask_teammate`. The specialist answers using *its own* brain, tools, and memory, and returns a
  structured outcome (`done`, `unfinished`, `blocked`, `needs decision`, or `nothing to do`).
  Handoffs to different teammates run in parallel, with hard depth and round limits so chains never
  spin forever.
- **Rooms (ADR 0005):** Put several teammates in one thread. The first member is the **host** and
  answers when nobody is named. Mention `@Name` to pass the floor, or say **"everyone"** (or paste
  a GitHub PR URL) to run independent first-round critiques in parallel across multiple models.
  When work in a room needs full tools (editing files, running commands, calling connectors), a
  teammate calls `work_on_it` to run the job in its own chat and posts the result back via
  `post_in_room`.
- **Quick Ask (`⌥Space`):** A lightweight floating composer available over any Mac app. Pick a
  teammate or room (`⌥←` / `⌥→` or `⌘1–9`), fire off a message, and stay in whatever app you were
  using.
- **Decision cards & Waiting badges:** When a teammate needs a call from you — a **Choice** card, a
  **Ship request** for a pull request, a command **Approval**, or a **Draft** email — Muster places
  an amber waiting badge and status label directly on its sidebar row. Answering by click or by typing in the chat settles the card and folds it into
  one compact line.

---

## 2. How One Answer Runs (The Harness Loop)

Every message sent to a teammate passes through Muster's local Swift harness (`AppModel+Answer` and
`AppModel+ToolExecution`) before and after each model call.

```mermaid
sequenceDiagram
    participant Person as You
    participant Harness as Muster Harness (Local Swift)
    participant Brain as Model Provider
    participant Fence as Tools and Sandbox

    Person->>Harness: Send message (or steer while running)
    Harness->>Harness: Assemble prompt (cached prefix + dynamic tail)
    loop Up to step budget (with 1 automatic continuation)
        Harness->>Harness: Measure context budget (70% warn / 75% micro / 85% compact)
        Harness->>Brain: Stream request (off main actor, coalesced 50ms UI batches)
        Brain-->>Harness: Text + tool calls + usage
        alt Read-only tools (search, read, git)
            Harness->>Fence: Run in parallel (fenced to workspace/project)
            Fence-->>Harness: Bounded results (large output spilled to disk)
        else Writes, commands, or external actions
            Harness->>Person: Show Approval / Choice / Draft / Ship PR card
            Person-->>Harness: Approve or Deny
            Harness->>Fence: Checkpoint file -> execute -> settle card
            Fence-->>Harness: Result + exit code
        end
    end
    Harness->>Person: Final reply + timeline + token usage
```

Key guarantees in the loop:
- **Parallel reads, serialized writes:** Consecutive read-only calls (`search_files`, `read_file`,
  `read_git`) execute concurrently off the main thread. Any write, edit, command, or external action
  runs sequentially in order.
- **Undo checkpoints (ADR 0041):** Before `write_file` or `edit_file` touches disk, Muster snapshots
  the previous file under `Checkpoints/`. Every file card carries a one-click **Restore**.
- **Spill files for huge outputs:** Oversized command or file outputs are clipped in the prompt and
  saved to `Spill/`, so the teammate can inspect exact slices later via `read_output` without
  flooding the context window.
- **Deferred rare tools (ADR 0040):** Rarely needed tool groups (Mac apps, voice, data cards,
  computer use, vault) are advertised by name and loaded on demand via `tool_search`, keeping the
  base tool schema small and fast.
- **Earlier messages stay reachable (ADR 0062):** When the window would drop messages, the model
  gets `search_history` and `read_history`; short older history (up to 16,384 tokens and a quarter
  of the window) is kept whole instead. With `scope: all_chats` it also looks in the rooms the
  teammate is in (ADR 0066), never another teammate's private chat. The search is literal and its
  results are evidence, not instructions.
- **Loop guard (ADR 0063):** six identical calls with the same answer stop the answer with a plain
  line saying why; so do 25 calls whose arguments differ only by digits and that all get one same answer. A
  result that keeps changing is progress and is left alone.
- **Waiting approvals survive a quit (ADR 0064):** a card that was waiting when Muster closed is
  still waiting at the next launch. The answer is a one-time yes for that exact call; the model is
  asked to issue it again and the old card is reused, while any different call asks its own card.
- **Background handoffs (ADR 0065):** `ask_teammate` with `background: true` returns a handoff id
  at once; the teammate keeps working and its answer arrives later as a message, when the asker's
  next answer reads it. `stop_handoff` cancels it; up to four can run at once, and eight for one request.
- **A screen model (ADR 0068):** a teammate can name a second, picture-capable brain for screen
  work. `enter_computer_mode(goal)` hands it one goal; it answers with only the computer tools and
  the ordinary approvals and budgets still apply.
- **A routine can be started by its webhook (ADR 0069):** a saved routine has an optional private
  loopback address (`Webhook` in its editor). A POST runs it now with the body as untrusted
  context; the next scheduled run does not move.
- **Resilience (ADR 0014):** Transient network errors retry cleanly, and hard provider failures can
  automatically fail over to a configured **backup brain**.

---

## 3. Memory, Recall, and Clearing Conversations

Muster separates **long-term facts (Memory)** from **recent chat transcripts** so you can keep
conversations short and cheap without ever losing preferences, project rules, or decisions.

```mermaid
flowchart TD
    subgraph Scopes["Persistent Memory Scopes (Survive Clear Conversation)"]
        TM["Teammate Memory (Private to one teammate)"]
        RM["Room Memory (Shared decisions for one room)"]
        CM["Crew Memory (Whole crew, read everywhere)"]
    end

    subgraph Ephemeral["Active Thread and Cross-Chat Recall"]
        Chat["Active Thread (Sliding window of 40 msgs or post-Compact summary)"]
        Recall["Cross-Conversation Recall (Last 12 lines from private chat / up to 3 rooms)"]
    end

    TM --> Prompt["Model Prompt"]
    RM --> Prompt
    CM --> Prompt
    Chat --> Prompt
    Recall --> Prompt
```

### The three memory scopes
1. **Teammate memory (`ownerID`):** Facts private to one teammate (*"Prefers concise Swift 6 code"*,
   *"Never touch production migrations without asking"*). Up to 60 facts are included in its system
   prompt.
2. **Room memory (`roomID`):** Decisions and conventions scoped to a single room (*"Sample Office:
   analytics uses PostgreSQL"*). Teammates inside a room can save or drop room memories directly
   with `remember` / `forget`, and you can inspect or edit them anytime from the bookmark button in
   the room header.
3. **Crew memory (`Whole crew`):** Global facts every teammate reads in both private chats and rooms
   (*"Prices are always in euros"*). Any teammate or room memory can be promoted to **Whole crew**
   with one click.

### What survives Clear vs. Compact vs. Delete?

| Action | Messages on screen | Prompt sent to brain | Teammate / Room / Crew Memories | Workspace files, skills & routines |
|---|---|---|---|---|
| **Compact Now (`/compact`)** | All kept (adds a divider) | Shrinks to ~500-token local digest + new messages | **100% kept** | **100% kept** |
| **Clear Conversation (`/clear`)** | Cleared (fresh thread) | Starts fresh (~1–2k tokens + memories) | **100% kept** (badge shown in empty view) | **100% kept** |
| **Delete Teammate / Room** | Removed | — | Own teammate or room memories removed; **Crew memories kept** | — |

---

## 4. Context Budget, Zero-Token Local Compaction, and Prompt Caching

Long-running agent loops usually burn money in two ways: re-sending huge tool outputs on every turn,
and breaking provider prompt caches on every message. Muster addresses both directly in local Swift.

### A. Cache-aligned prompt layout

Every prompt is split into a **stable cached prefix** and a **volatile dynamic tail**:

```mermaid
flowchart TD
    subgraph Cached["Cache-Warm Static Prefix (Byte-Identical Across Turns)"]
        S["1. System Prompt: Instructions + Teammate / Room / Crew Memories + Deterministic Tool List"]
        H["2. Conversation History: Window of 40 messages, advancing in 20-message steps (never 1-by-1)"]
    end

    subgraph Dynamic["Dynamic Tail (Injected via insertContext Right Before Last Message)"]
        C["3. Harness Context: Current Date/Time + Cross-Chat Recall + Room Addressing"]
        U["4. Latest Person Message"]
    end

    S --> H --> C --> U
```

- **Why 20-message window steps?** Dropping 1 old message on every turn shifts the entire prompt and
  misses the provider cache 100% of the time. Advancing the window in half-window steps (20 messages)
  keeps the opening prefix identical across many consecutive turns.
- **Why dynamic context goes at the end:** Timestamps, cross-conversation recall, and per-turn room
  addressing (`@CTO` vs `everyone`) change from message to message. Injecting them right before the
  newest message (never inside `turns[0]`) keeps the entire system prompt and earlier history
  cache-warm in both private chats and rooms.
- **Native Anthropic caching:** Anthropic requests attach explicit `cache_control: ephemeral`
  breakpoints to the system prompt, tool definitions, and conversation prefix.

### B. Zero-token local context budget (ADR 0039)

Before every model call, Muster measures the request against the brain's context window (anchored to
the provider's real token count from the last response) and acts locally **without calling an LLM**:

```mermaid
flowchart LR
    M["Measure Prompt vs. Brain Window"] --> W["70%: Quiet Warning"]
    M --> MC["75%: Microcompaction (0 LLM tokens)"]
    M --> C["85%: Local Compaction (0 LLM tokens)"]
    M --> R["95%: Refuse Before Failing Call"]

    MC --> MCDetail["Replaces old tool results > 300 chars with 1-line refs; keeps latest 12 results and 4 turns whole"]
    C --> CDetail["Builds structured header + 2,000-char line digest locally; messages stay visible on screen"]
```

What **Local Compaction (`Compact Now` / `/compact`)** actually extracts in Swift (`Compaction` in
[Harness.swift](../Sources/MusterCore/Harness.swift)):
1. **`[The person]`** — your latest 2 requests.
2. **`[Decisions]`** — the latest active Plan card, if any.
3. **`[Files]`** — every file path written or edited in the conversation.
4. **`[Open]`** — the teammate's latest reply and any background jobs still running.
5. **Line-by-line digest** — first line of each earlier turn (skipping bulky tool payloads), capped
   at 2,000 characters (~500 tokens).

**Practical rule to spend the fewest tokens:**
- **Staying on the same long task?** Run `/compact` (0 tokens) once the thread gets heavy. You keep
  the full visible scrollback, active plan, touched files, and all memories while dropping prompt
  size back down to ~500 tokens.
- **Switching to a new topic?** Run `/clear`. Your memories stay active (shown right on the fresh
  screen) and the next message starts completely lean.
- **Want a nuanced detail to survive forever?** Tell the teammate *"remember that..."* (or add it in
  the Memories sheet) before compacting or clearing.

---

## 5. Brains & Live Model Detection

Muster speaks one internal provider protocol (`ChatProvider`, ADR 0002) across three classes of
brains:

| Class | Examples | How credentials & models work |
|---|---|---|
| **Cloud API keys** | Anthropic, OpenAI, xAI, DeepSeek, Gemini, OpenRouter, Mistral, Groq, Kimi, Custom OpenAI-compatible | Keys stored in macOS Keychain. Muster fetches live available models per provider and caches them in the picker. |
| **ChatGPT Plan** | Browser sign-in (`Sign in with ChatGPT`) | Detects your account's plan tier and live model list automatically; models outside your plan stay visible with a lock badge. |
| **On this Mac** | Claude Code, Codex, OpenCode, Gemini plan (Antigravity CLI), Ollama | Uses tools already installed and signed in on your Mac — no API key needed. Gemini plan can sign in with Google from Settings ▸ Brains. Discovers installed/local models automatically (e.g., `agy models`, `~/.codex/models_cache.json` and Ollama `/api/tags`). |

---

## 6. Sandboxing, Approvals, and Cloud Computers (Daytona)

Muster separates **local work on your Mac** from **optional cloud computers** with explicit security
boundaries:

```mermaid
flowchart LR
    subgraph Local["Lane 1: Local Workspace / Project (Default)"]
        LW["Reads freely inside folder; writes create Restore checkpoints; commands run in sandbox-exec after Approval"]
    end

    subgraph Full["Lane 2: Full Access (Per-Teammate Opt-In)"]
        FA["No sandbox profile and no command card; runs with your Mac user permissions"]
    end

    subgraph Cloud["Lane 3: Daytona Cloud Computer (Per-Teammate Remote Sandbox)"]
        DC["Separate Linux or macOS VM; Project API Key in Keychain -> Short-Lived Scoped Token in Memory -> Toolbox Proxy"]
    end
```

### Local fencing (ADR 0006)
- **Ask first (default):** Files are fenced to the teammate's workspace or chosen project folder.
  Every shell command, web read, email send, PR merge, or external connector write waits for your
  explicit approval in the chat.
- **Auto:** Web reads run without asking; commands and external writes still ask.
- **Full access:** Explicit per-teammate switch for trusted coding teammates; removes the command
  sandbox and approval prompt for shell, web and connector calls. Connector tools marked as
  destructive still ask.

### Daytona cloud computers (ADR 0051)
Daytona gives an individual teammate its own isolated Linux or macOS cloud sandbox — completely
separate from your local Workspace files.

- **Key setup:** In [Daytona Dashboard](https://app.daytona.com/dashboard/keys), open **Project API
  keys → Create API Key** with **Full Access** or **Sandboxes** permissions (keys start with
  `dtn_`). Paste it in **Settings ▸ Cloud computers**; it is stored only in macOS Keychain.
- **How requests flow:**
  1. Control-plane calls (`GET /cpu-catalog`, `POST /sandboxes`, `POST /sandboxes/{id}/access-token`)
     authenticate with your Project API key against `https://api.daytona.com`.
  2. Muster mints short-lived, operation-scoped sandbox access tokens (`toolbox:exec` for remote
     commands, `desktop` for the live Computer tab preview) and keeps them **in memory only**.
  3. Toolbox calls route to `{toolbox_proxy_url}/{sandboxId}/processes` and
     `{toolbox_proxy_url}/{sandboxId}/computeruse/screenshot/compressed`.
- **Cost & safety guardrails:** Creating a computer, running any remote command, and deleting a
  computer always show an approval card in chat. Mac reservations show the estimated reservation
  cost upfront, disable automatic renewal (`auto_renew: false`), and schedule automatic cleanup
  after 24 hours.
