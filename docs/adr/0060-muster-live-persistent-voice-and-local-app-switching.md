# Muster Live: persistent voice control and bounded local app switching

Muster already offers turn-taking voice calls (ADR 0042) and one-shot push-to-talk in Quick Ask
(ADR 0058). Both follow a listen-wait-reply loop that blocks new instructions until the brain
finishes and cannot switch Mac apps locally without a model round-trip. Muster Live introduces a
persistent, interruptible voice session for one teammate ([0005-muster-live.md](../specs/0005-muster-live.md)).

**Separate from Call and Push-to-Talk; one microphone owner.** Live is an ephemeral, per-teammate
session stored only in memory (never in `state.json`). It separates microphone state from task
work state so the person can speak corrections or `"para"` / `"stop"` while a teammate is working.
`MicrophoneOwner` ensures only one feature (`Call`, `PushToTalk`, or `Live`) holds the microphone
at a time; existing Call, dictation, Chat, and Quick Ask tap/hold speech keep their behavior.

**Bounded per-session permissions chosen in `Start Live`.** Opening or focusing a verified
installed Mac app in under 2 seconds requires bypassing the LLM for explicit local phrases such
as `"Abre Safari"`, `"Métete a Google Chrome"`, or `"Vuelve a Safari"`. When starting Live, the
person explicitly reviews and toggles bounded per-session permissions in the `Start Live` card.
Sensitive permissions are **never** persisted across sessions in `UserDefaults` or `state.json`,
default to off on every new Live session, expire immediately when Live closes, sleeps/locks,
turns off Other apps, or enters `hand_over`, and never apply to ordinary chat or unattended routines:

- **Local app switching (`allowLocalAppLaunch`, off by default per session):** opens or focuses
  verified installed apps via `NSWorkspace` (bundle ID + localized names; ambiguous names ask rather
  than guess; negations, quotes, paths, and incomplete fragments are rejected). Applies strictly to
  direct spoken requests from the person while Other apps is enabled; never granted to remote models.
- **Local `https://` website opening (`allowLocalURLOpen`, off by default per session):** opens
  explicit public `https://` URLs or bare domains in the named or default verified browser via
  `NSWorkspace` without waiting on the LLM (e.g. `"Abre example.org en Safari"`). Strictly rejects
  non-HTTPS schemes (`file://`, `javascript:`, `data:`, `ssh://`), loopback/link-local hosts,
  embedded credentials, shell syntax, negations, and quotes. Never granted to remote models.
- **Session safe-desktop grant (`allowSessionSafeDesktop`, off by default per session):** when
  explicitly enabled for that Live session, pre-approves `look_at_app` reads and strictly bounded
  `.localUIEdit` actions (`type_in_app` **without** `submit: true`) **only** for the active,
  unmuted, Live-owned turn matching that exact `runID`, `desktopGeneration`, `desktopMode`, and
  `takeoverEpoch`. Ordinary chat turns (`send(...)`) NEVER inherit Live session privileges even
  on the same teammate. **Non-negotiable boundaries that NEVER bypass confirmation or `hand_over`:**
  `submit: true` (`AXConfirm`, which can submit forms or trigger navigation and always asks an
  explicit confirmation card and checks `AXError`), protected controls (passwords, payments,
  security/Keychain), untyped or external/destructive actions (send, pay, post, delete), Guide and
  Preview zero-mutation guarantees, and Drive remaining disabled (ADRs 0006, 0024, 0025, 0058, 0059).
  Entering `hand_over` permanently revokes `allowSessionSafeDesktop` for that Live session.

**Immediate local interruption, scoped cancellation, and Other apps alignment.** `"Para"` / `"stop"`
and `"deja de escuchar"` / `"close live"` execute locally before any model or queue, cancelling any
queued local app/URL launch before each `NSWorkspace` open or activation fallback (an
already-dispatched launch cannot be undone). Cancelling a task, closing Live, or speaking a new
voice instruction operates **only** on Live-owned work (`liveOwnedRunID`) and never cancels, replaces,
or mixes into an in-flight ordinary chat run on the same teammate or on other teammates. Turning off
Other apps (`setComputerUse(false)`) immediately stops any desktop-capable Live session so read-only
Guide is never downgraded to write-capable Chat and local launches stop immediately. Spoken words
never approve a pending card.

**Local-first on-device speech; optional Realtime audio behind explicit consent; continuous vision
disabled.** Live always requires on-device speech recognition
(`SFSpeechRecognizer.supportsOnDeviceRecognition`), failing explicitly
(`CallError.onDeviceSpeechUnavailable`) rather than silently uploading microphone audio to Apple
servers — even when optional PCM16 streaming to a chosen Realtime provider is enabled. Documented
public Realtime WebSocket APIs connect **only after** microphone authorization succeeds, only when
the teammate's brain has compatible API credentials (never assuming ChatGPT plan OAuth or local CLIs
authorize Realtime), and only with explicit per-session opt-in. Outgoing PCM16 chunks pass through an
ordered, bounded queue tied to session, generation, and audio epoch that is invalidated immediately
before dispatch on mute, handover, speech ducking, error, or close:

- **OpenAI Realtime (`wss://api.openai.com/v1/realtime`):** streams live PCM16 audio over the
  user's own OpenAI API key (`allowRemoteRealtimeAudio`) with server turn detection, barge-in,
  and strictly local `stop_task` tool only (never `open_app` or `open_url`).
- **Google Gemini Live (`wss://generativelanguage.googleapis.com/...BidiGenerateContent`):**
  streams live PCM16 audio (`allowRemoteRealtimeAudio`) over the user's own Gemini API key with
  strictly local `stop_task` tool only. Continuous background vision (`allowLiveVisionFrames`) is
  **disabled** until routed through `DesktopSessionController` with complete AX coverage, secret
  exclusion, and explicit per-image remote transfer consent; `GeminiLiveTransport` enforces real
  JPEG magic-byte validation (`0xFF 0xD8 0xFF`) and `LiveVisionStreamer` re-validates session/target
  tokens after capture so in-flight frames are discarded on mute, handover, close, or target change.

**Always visible, fail-closed on lifecycle boundaries.** Live starts off and runs only while its
persistent indicator (floating capsule or Notch Island, working on Macs with or without a notch
without stealing focus) is visible. Listener audio and transcript callbacks are stamped synchronously
at origin (`LiveEventGate`) before hopping to `MainActor`, so mute, `stopLiveTask`, `hand_over`,
speech ducking, errors, or close immediately invalidate already-queued callbacks while keeping fresh
post-resume commands responsive. Entering `hand_over` (or starting Live during a handover) expires
all sensitive per-session grants (`allowSessionSafeDesktop`, `allowLocalAppLaunch`,
`allowLocalURLOpen`, `allowRemoteRealtimeAudio`, `allowLiveVisionFrames`) and disconnects Realtime
transport until explicitly re-authorized; Live stays paused/muted across nested or concurrent
`hand_over` sessions until the last handover ends, preserving any manual mute (ADR 0025). Closing
Live, hiding the indicator, quitting Muster, audio errors/interruptions, revoking permissions,
turning off Other apps, Mac sleep, screen lock, or double-Escape immediately stops listening and
releases microphone taps, audio engines, queued local actions, audio queues, and Realtime
connections (including late connects finishing after cancel); Live never restarts on unlock. Audio,
partials, and frames are never persisted.

**Amendment (ADR 0061):** [ADR 0061](0061-full-live-drive-multimodal-and-triggers.md) adds an
explicit, non-persistent **Full Live / Drive** opt-in tier on top of Live for multimodal
screen/camera streaming, guarded physical Drive (`CGEvent`), model-accessible `open_app`/`open_url`,
and local sound/gesture armed triggers. Standard Live (`allowFullLiveDrive == false`) keeps every
restriction in this ADR unchanged.
