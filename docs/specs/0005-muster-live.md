# Spec 0005 · Muster Live

## Overview

Muster Live adds a persistent, hands-free voice control session for a single chosen teammate. Once started from Quick Ask, Quick Ask dismisses, the person continues working in any macOS app, and a compact persistent floating capsule (plus Notch Island integration on notched displays) shows who is listening, what the teammate is doing, and immediate controls to mute, stop the current task, or close Live.

Live is strictly clean-room, implemented in native Swift using documented public macOS frameworks (`AVFoundation`, `Speech`, `AppKit`/`NSWorkspace`, `ApplicationServices`, `Network`/`URLSessionWebSocketTask`). It preserves all existing Muster security, approval, privacy, and clean-room invariants (ADRs 0001, 0006, 0018, 0023–0025, 0042, 0058, 0059).

## Goals & Non-Goals

### Goals
- **One activation, continuous listening:** Start Live once from Quick Ask; speak consecutive instructions without clicking the microphone, holding keys, or reopening chat between turns.
- **Immediate local execution (`p50 <= 1 s`, `p95 <= 2 s` warm):** Open, focus, and switch between verified installed macOS apps locally via `NSWorkspace` without waiting on any model or network call.
- **Full-duplex tasking & interruption:** Listen for new instructions while a previous task runs. Process `"para"` / `"stop"` and `"deja de escuchar"` / `"close live"` locally with immediate priority. Supersede active plans cleanly on mid-task voice corrections (e.g. `"Busca hoteles en Madrid"` -> `"mejor en Barcelona"`) while keeping bounded context.
- **Notch & non-notch visibility:** Persistent non-activating floating capsule visible across Spaces and full-screen auxiliary spaces without stealing focus, plus Notch Island integration when a notch is present.
- **Optional low-latency Realtime transport:** Connect to a documented public Realtime WebSocket API only when compatible credentials exist and the person gives explicit informed consent; keep on-device speech + Muster brain as the default local-first fallback.
- **Zero weakened safety boundaries:** Preserve per-step approval cards, one-shot capture/transfer consent, complete AX coverage checks, `hand_over`, language-independent effect evidence, and keep Drive disabled.

### Non-Goals
- No private macOS APIs, Spotlight/Finder/shell/AppleScript app launching, or arbitrary path execution.
- No automatic microphone start on launch, unlock, or wake.
- No silent conversion of ChatGPT plan OAuth sessions or local coding CLIs into Realtime API sessions.
- No enabling Drive or physical input synthesis.

## Architecture

### 1. Ephemeral Live Session & Continuous Audio (`LiveSession.swift`, `LiveAudio.swift`)
- `LiveSession` is ephemeral (memory-only, never written to `state.json`), isolated to one `agentID`, carrying `id`, monotonic `generation`, `localeIdentifier`, teammate `desktopMode`, and explicit `LivePermissions`.
- **Separated states:** `micState` (`.off`, `.starting`, `.listening`, `.muted`, `.pausedForHandOver`, `.pausedForSpeechOutput`, `.permissionDenied`, `.error`) is strictly decoupled from `workState` (`.idle`, `.launchingApp`, `.working`, `.waitingApproval`, `.interrupted`, `.failed`).
- **Single microphone owner:** `MicrophoneOwner` arbitrates mutual exclusion across `Call`, `PushToTalk`, and `Live`. Starting Live yields any other mic owner cleanly; existing Call, dictation, Chat, and Quick Ask tap/hold speech keep their behavior.
- **Continuous capture & fast endpointing:** `LiveSpeechSegmenter` tracks per-segment IDs (`segmentID`), fast configurable end-of-utterance detection (default 450 ms), seamless recognizer renewal without dropping the start of the next utterance (rolling audio buffer during recognizer rotation), per-segment deduplication that still permits two deliberate identical consecutive commands, and self-speech echo suppression so teammate audio output never loops back into commands.
- **Output policy:** Live begins with concise visual feedback; spoken replies are optional (`allowSpokenOutput = false` by default) and strictly single-stream (never overlapping two spoken replies).

### 2. Deterministic Local Command Lane (`LiveCommandParser.swift`, `LiveAppLauncher.swift`)
- Deterministic, accent- and case-insensitive parser supporting Spanish and English:
  - **Immediate local controls:** `.stopTask` (`para`, `detente`, `cancela`, `stop`, `cancel`), `.closeLive` (`deja de escuchar`, `cierra live`, `stop listening`, `close live`), `.muteMic` (`silencia`, `mute`).
  - **Local app switching:** `.openOrFocusApp(query)` (`abre`, `ahora abre`, `vuelve a`, `cambia a`, `open`, `switch to`, `back to`, `focus`, etc.) evaluated only on finalized utterances.
  - **Strict rejections:** Negations (`no abras Safari`, `don't open Safari`), quotes/reported speech, URLs/domains/paths/shell metacharacters, incomplete fragments, and multi-action sentences never trigger local app launch.
- **Verified `NSWorkspace` launcher:** Resolves names against installed `.app` bundles (bundle ID, display name, localized names, running apps) via `FileManager` + `Bundle` + `NSWorkspace`. Ambiguous matches ask the person instead of guessing. Launches/activates via `NSWorkspace.shared.openApplication(at:configuration:)` and confirms frontmost identity (`frontmostApplication?.bundleIdentifier`).
- **Bounded per-session authorization:** Starting Live presents an explicit opt-in toggle authorizing Live to open/focus verified local apps during that session. This authorization applies **only** to direct spoken requests from the person; it is **never** granted to the LLM, never uses Full Access, and never covers URLs, typing, clicking, sending, paying, deleting, or Drive.

### 3. Model Routing, Context & Realtime Transport (`AppModel+Live.swift`, `LiveRealtime.swift`)
- Complex directives route through `AppModel` -> `DesktopCoordinator` -> `DesktopSessionController` using the live frontmost app at utterance time (never reusing Quick Ask's initial app).
- Bounded rolling context (`LiveContextTurn`, max 6 concise text summaries, zero old images) preserves continuity across utterances without resending full chat history or stale frames.
- `LiveRealtimeCapability` evaluates the teammate's configured brain honestly:
  - Documented OpenAI Realtime WebSocket API (`wss://api.openai.com/v1/realtime`) is offered only when the teammate uses an OpenAI API key provider AND the person explicitly consents to remote audio (`allowRemoteRealtimeAudio`).
  - ChatGPT plan OAuth sessions, local coding CLIs, and non-Realtime providers stay on on-device speech + Muster's brain, surfacing clearly what works locally and what requires changing brains—never switching providers, credentials, or cost silently.

### 4. Interruptions, Lifecycle & Privacy
- `"Para"` / `"Stop"` cancels the active teammate run, bumps `AnswerScope` generation and `takeoverEpoch`, settles pending approvals for that teammate as denied, stops spoken output, and keeps Live listening—without disturbing other teammates or ordinary chat.
- A new request made while the teammate works waits its turn (up to five, shown as “Next”); `"para"` forgets them. Only a correction replaces the work in progress.
- Mid-task voice corrections supersede the active plan before any further steps execute and carry forward a concise summary of the interrupted request.
- Dictated text is **never** interpreted as an approval for a pending card.
- Live starts off and activates only on an explicit user gesture. Closing Quick Ask after starting Live does not stop Live. Closing Live, quitting Muster, revoking permissions, Mac sleep, screen lock, double-Escape emergency stop, or hiding/closing the Live control UI immediately stops Live and releases microphone taps, audio engines, realtime sockets, and tasks. Live never auto-restarts on unlock.
- During `hand_over` or secret entry, Live automatically pauses listening (`.pausedForHandOver`).
- Audio buffers, partial transcripts, captured frames, and secrets are never written to `state.json`, diagnostics, or logs.

### 5. UI Integration & Verification
- **Quick Ask:** Existing mic tap/hold stays unchanged. An unambiguous `Live` control lets the person review/toggle bounded local app switching, optional voice output, and privacy disclosure, then start Live and dismiss Quick Ask.
- **Persistent Floating Capsule (`LiveCapsulePanel`) & Notch Island (`NotchIsland`):** Non-activating, visible across Spaces and apps, works with or without a notch, shows teammate `AgentAvatar`, live mic/activity state, active app, Mute, Stop task, Close Live, and inline approval cards.
- **Metrics & Verification:**
  - Monotonic-clock latency metrics (`LiveLatencyMetrics`, zero content) separating `endpointing`, `transcription`, `decision`, `dispatch`, `confirmation`, total time, warm vs cold starts, and simulated vs test-audio vs live-mic sources.
  - Swift Testing offline regressions (`MusterLiveTests.swift`) + disposable-app `NSWorkspace` real-launch latency benchmark (30+ warm iterations + cold start).
  - Matched Light & Dark snapshots for Live start, listening, working, interruption, muted, permission denied, approval, and closed states.

## Roadmap (Phases & Local Commits)

1. **Phase 0:** Spec 0005, ADR 0060, Glossary & architecture documentation.
2. **Phase 1:** Ephemeral `LiveSession`, `LiveLatencyMetrics`, `MicrophoneOwner`, `LiveSpeechSegmenter`, and `ContinuousSpeechListener`.
3. **Phase 2:** Deterministic Spanish/English `LiveCommandParser` and verified `NSWorkspace` `LiveAppLauncher`.
4. **Phase 3:** `LiveRealtime` transport/capability evaluation and full `AppModel+Live` integration (local lane, interruption/plan replacement, `AnswerScope`/`takeoverEpoch` cancellation, handover/sleep/lock guards).
5. **Phase 4:** `Theme.Live`, Quick Ask Live trigger, `LiveCapsulePanel` (notch + non-notch), `NotchIsland` integration, `MusterApp` lifecycle hooks, and `MusterSnapshot` Light/Dark states.
6. **Phase 5:** Permanent Swift Testing regressions, 30+ iteration warm & cold latency benchmarks (simulated + real disposable `.app` bundle), full build/test/offline/bundle/codesign verification, and consolidated audit report.
7. **Phase 6 (Live v2 — Hardened Session Grants & Realtime Audio):**
   - Bounded, non-persistent per-session opt-ins in `Start Live` (default off every session): `allowLocalAppLaunch` and `allowLocalURLOpen` (`https://` only in verified browsers, bound strictly to direct spoken commands while Other apps is enabled and NEVER granted to remote models), `allowSessionSafeDesktop` (pre-approved reads & strictly bounded `.localUIEdit` actions WITHOUT `submit: true`, scoped strictly to the active unmuted Live-owned `runID`/`desktopGeneration`/`desktopMode`/`takeoverEpoch` — never inherited by ordinary chat, reset on handover/close, with protected controls, `submit: true`/`AXConfirm`, external/destructive actions, Guide/Preview zero-mutation, and Drive-disabled strictly enforced), and `allowRemoteRealtimeAudio` (real PCM16 audio streaming to OpenAI Realtime or Gemini Live with `stop_task` only and separated local/remote lanes).
   - Continuous background vision (`allowLiveVisionFrames`) remains disabled until routed through `DesktopSessionController` with complete AX coverage, secret exclusion, and explicit per-image remote transfer consent.
   - Native `AXConfirm` submit support on `type_in_app` (`submit: true`) checks `AXError` and always requires an explicit approval card naming `AXConfirm`.
   - On-device speech recognition is strictly required when remote audio is off (failing explicitly if unavailable), and all error/interruption/stop/close/disable-Other-apps boundaries release the microphone, cancel queued local launches before `NSWorkspace`, and preserve in-flight ordinary chat runs.
   - Clean chat bubbles (internal Live context kept in `ChatMessage.context`), adaptive endpointing (`0.45 s` local / `1.35 s` conversational), and a direct Live entry in both Quick Ask and the chat's tools at the top of the window.
