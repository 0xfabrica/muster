# Spec 0006 · Muster Full Live / Drive

## Overview

Muster Full Live / Drive builds on Other apps (Spec 0004) and Muster Live (Spec 0005) to add an
explicit, per-session opt-in **Full Live** mode where a single chosen teammate can see the live
screen (and optional ephemeral camera), drive the Mac with a real physical pointer and keyboard,
open verified Mac apps and public `https://` URLs directly from the model turn, and execute
user-armed actions on real-time local sound or hand-gesture triggers (such as a finger snap).

Full Live is strictly clean-room, built solely on documented public macOS frameworks
(`AVFoundation`, `Speech`, `SoundAnalysis`, `Vision`, `ScreenCaptureKit`, `CoreGraphics`/`CGEvent`,
`AppKit`/`NSWorkspace`, `ApplicationServices`, `Network`/`URLSessionWebSocketTask`) and documented
public provider APIs using the user's own API key. It never copies code, private APIs, assets, or
protocols from any other product.

## Relationship to Existing Modes and ADRs

Full Live is **off by default on every session**, never persisted in `UserDefaults` or
`state.json`, never enabled in ordinary chat or unattended routines, and never an automatic
fallback from `Guide`, `Preview`, `Background`, or standard `Live`. All ADR 0006, 0024, 0025,
0058, 0059, and 0060 guarantees remain untouched when Full Live is off. See
[ADR 0061](../adr/0061-full-live-drive-multimodal-and-triggers.md) for the exact scope and
amendments.

## Goals & Non-Goals

### Goals
- **Low-latency multimodal streaming (audio + screen + optional camera):**
  - **Gemini Live API** (`BidiGenerateContent` WebSocket): bidirectional PCM16 16 kHz audio input,
    privacy-gated throttled screen JPEG frames (1–3 fps, `<= 150 KB`, validated `0xFF 0xD8 0xFF`),
    optional ephemeral camera JPEG frames (`AVCaptureSession`, 1–2 fps, `<= 100 KB`, memory-only),
    optional native PCM 24 kHz audio playback with instant barge-in interruption, and Full Live
    bidirectional `toolCall`/`toolResponse`.
  - **OpenAI Realtime API** (`wss://api.openai.com/v1/realtime`): bidirectional PCM16 audio input
    + Full Live tool calls (`open_app`, `open_url`, `drive_*`, `arm_trigger_action`,
    `stop_task`). It gets no pictures of the screen.
  - **Anthropic (Claude) and other vision-capable brains:** fast on-turn multimodal fallback
    attaching a fresh privacy-gated ephemeral screen (and optional camera) `TurnImage` to the
    Live-owned turn without persisting any image bytes.
- **Physical Drive (`CGEvent`) + model-accessible `open_app` / `open_url`:**
  - Real `CGEventDriveInputSink` supporting smooth cursor movement, left/right/double click, drag,
    scroll, Unicode typing, and named key shortcuts (`cmd+l`, `cmd+shift+n`, `return`, etc.).
  - Every synthesized `CGEvent` carries a dedicated `eventSourceUserData` magic tag
    (`0x4D55_5354_4552_4452`) so Muster's own input never false-triggers the human kill-switch.
  - Non-activating, click-through `DriveCursorOverlayPanel` shows where the teammate's cursor is
    acting, respecting Reduce Motion.
  - Model tools (`open_app`, `open_url`, `drive_move`, `drive_click`, `drive_drag`, `drive_scroll`,
    `drive_type`, `drive_key`, `arm_trigger_action`, `disarm_trigger_action`,
    `capture_screen_frame`) are exposed and dispatched **only** when Full Live / Drive is active
    and authorized for the exact `(runID, liveSessionID, liveGeneration, takeoverEpoch)`.
- **Instant physical kill-switch:**
  - Any real human pointer movement (`> 6 pt`), mouse click, key press, or double-Escape (`Esc ×2`)
    while Drive is running or armed immediately stops `DriveSessionGuard`, releases all held mouse
    buttons and modifier keys on every exit path, discards all remaining queued events, disarms
    every armed action, cancels the active Live task/Realtime response, and pauses Full Live Drive
    with a clear `"Paused — you took control"` notice. While Drive only waits for an armed trigger,
    pointer movement alone does not count (ADR 0061).
- **Automatic privacy gating on sensitive apps & handovers:**
  - `LiveSensitiveAppFilter` automatically pauses screen streaming, camera streaming, Drive input,
    and trigger execution whenever the frontmost app is a credential/password/Keychain manager
    (Passwords, Keychain Access, 1Password, Bitwarden, Dashlane, LastPass, KeePassXC,
    SecurityAgent) or a focused `AXSecureTextField` / `hand_over` is active.
  - Entering `hand_over`, sleep, screen lock, turning off Other apps, or closing Live immediately
    revokes every sensitive Full Live grant and releases mic, camera, screen capture, Drive, and
    Realtime sockets.
- **Real-time local sound & gesture triggers + Armed actions:**
  - On-device sound detection via Apple `SoundAnalysis` (`SNAudioStreamAnalyzer` +
    `SNClassifySoundRequest` v1 for `finger_snapping`, with confidence threshold and cooldown) plus
    pluggable local impulse fallback and injectable test detector.
  - On-device hand-gesture detection via Apple `Vision` (`VNDetectHumanHandPoseRequest`) over
    ephemeral in-memory camera frames (thumbs up, open palm stop) without uploading camera
    frames unless camera streaming is separately opted in.
  - **Armed actions (`LiveArmedAction`):** explicit, single-shot, time-bounded (default 120 s TTL),
    visible in the Live capsule HUD with a one-click `Disarm` button, and immediately disarmed on
    kill-switch, stop, mute, handover, sensitive app, or session close.

### Non-Goals
- No persistence of screen frames, camera frames, audio buffers, or sensitive Full Live toggles
  across sessions.
- No private macOS APIs, accessibility bypasses, or silent elevation of ordinary chat / routines.
- No automatic Drive execution over password managers, Keychain prompts, or payment fields.
- No unsupervised background execution when the Live HUD capsule is hidden or closed.

## Architecture

1. **`LiveFullDrive.swift` (`MusterCore`):**
   - `DriveSyntheticEventTag`, `DriveMouseButton`, `DriveKeyCombo`, `DriveMotionPlanner`,
     `CGEventDriveInputSink`, `DriveCursorIndicator`.
   - `LiveSensitiveAppFilter`: deterministic bundle-ID/name filter for password/security apps.
   - `LiveTriggerKind`, `LiveTriggerDetection`, `LiveArmedAction`, `LiveArmedActionPayload`,
     `LiveSoundTriggerDetecting` (`SoundAnalysisSnapDetector`), `LiveHandGestureClassifier`
     (`Vision` landmark geometry + `VNDetectHumanHandPoseRequest`).
2. **`LiveMultimodal.swift` (`MusterCore`):**
   - `LiveScreenFrameCapturing` + `SystemLiveScreenCapturer` (`ScreenCaptureKit`, 1–3 fps JPEG
     validated `0xFF 0xD8 0xFF`, `<= 150 KB`, max 1024 px, in-memory only).
   - `LiveCameraCapturing` + `AVCaptureSessionCameraCapturer` (`AVCaptureSession`, 1–2 fps JPEG
     `<= 100 KB`, max 640 px, in-memory only, instant teardown).
   - `LivePCM24AudioPlayer` (`AVAudioEngine` + `AVAudioPlayerNode` for Gemini Live native 24 kHz
     PCM playback with instant barge-in stop).
3. **`LiveRealtime.swift`, `LiveSession.swift`, `AppModel+Live.swift`, `AppModel+ToolExecution.swift`:**
   - Extend `LivePermissions` with `allowFullLiveDrive`, `allowLiveCameraFrames`,
     `allowLiveTriggers`, `allowArmedExternalActions` (all `false` by default, all revoked on
     handover/close/kill-switch/Other-apps-off).
   - Extend `GeminiLiveTransport` and `OpenAIRealtimeTransport` to advertise Full Live tools ONLY
     when `enableFullLiveDriveTools == true`, stream screen+camera frames when opted in, and handle
     optional Gemini native audio output.
   - Wire `triggerDriveKillSwitch(reason:)`, `armLiveAction(...)`, `disarmLiveAction(...)`,
     `handleLiveTriggerDetection(...)`, Full Live Drive tools in `AppModel+ToolExecution` and
     `AppModel+Answer`, and sensitive-app pause checks.
4. **`MusterUI` & `Muster`:**
   - `DriveCursorOverlayPanel.swift`: non-activating click-through cursor halo + teammate badge and
     `DriveKillSwitchMonitor` (filtering out `DriveSyntheticEventTag.musterMagic`).
   - `LiveCapsulePanel.swift`, `QuickAskPanel.swift`, `NotchIsland.swift`: permanent Mic / Screen /
     Camera / Drive / Trigger sensor pills, `ArmedActionBanner`, `DriveActiveBanner`, and
     non-persistent Full Live opt-in controls in `Start Live`.
   - `scripts/bundle.sh`: add `NSCameraUsageDescription` and `NSScreenCaptureUsageDescription`.
   - `MusterSnapshot`: add `--live-full-drive` and `--live-armed` snapshot states in Light & Dark.

## Verification

- `swift build` with zero warnings.
- `./scripts/test.sh`, `./scripts/test-offline.sh`, and `./scripts/test-offline.sh --no-parallel`
  passing all existing 772 tests plus new offline regression suites for Full Live / Drive,
  synthetic-event kill-switch filtering, held-input cleanup, sensitive-app blocking, camera/screen
  teardown, Gemini/OpenAI Full Live wire framing, sound/hand-pose trigger classifiers, and armed
  action single-shot/expiry/revocation guarantees.
- Light & Dark visual snapshots for Full Live Drive and Armed Action states via `MusterSnapshot`.
- Signed Release bundle `./scripts/bundle.sh` verified with `codesign --verify --deep --strict`.
- Hardware verification checklist for live mic >55 s, real audio route change, real camera LED
  teardown, real `CGEvent` kill-switch on mouse move & `Esc ×2`, real finger snap, and live Gemini
  Live WebSocket session.
