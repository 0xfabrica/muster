# Full Live / Drive: opt-in multimodal streaming, physical Drive, and local triggers

ADRs 0006, 0024, 0058, 0059, and 0060 deliberately kept physical pointer/keyboard Drive disabled,
continuous screen streaming off, `open_app`/`open_url` unavailable to remote models, and every
external action behind an individual chat approval card. Those defaults remain the right baseline
for ordinary chat, Guide, Preview, Background, and standard Live sessions.

However, hands-free multimodal operation — watching the live screen and optional camera while
speaking, opening apps inside compound requests, moving the cursor directly on custom canvases or
web apps, and firing a pre-armed action with a finger snap or hand gesture — requires a distinct,
explicitly consented operating tier ([0006-full-live-drive.md](../specs/0006-full-live-drive.md)).
Rather than silently weakening existing ADRs, this ADR defines **Full Live / Drive** as an explicit,
ephemeral, per-session opt-in with its own hard safety contract.

**Off by default every session; never persisted; never inherited.** `allowFullLiveDrive`,
`allowLiveVisionFrames`, `allowLiveCameraFrames`, `allowLiveTriggers`, and
`allowArmedExternalActions` all default to `false` on every `Start Live`, are never saved to
`UserDefaults` or `state.json`, and expire immediately on session close, `hand_over`, Mac sleep,
screen lock, turning off Other apps, or emergency stop. Ordinary chat, handoffs, and unattended
routines never inherit Full Live / Drive privileges. When `allowFullLiveDrive == false`, all ADR
0058, 0059, and 0060 restrictions remain strictly unchanged (`open_app`/`open_url` refused to
remote models, continuous vision off, Drive disabled).

**Physical Drive (`CGEvent`) with synthetic-event tagging and instant human kill-switch.** When
`allowFullLiveDrive == true` and all five `DrivePreconditions` hold (explicit opt-in, exclusive
desktop ownership via `DesktopCoordinator`, visible HUD/cursor status, armed stop controls, and
Accessibility permission), `CGEventDriveInputSink` executes pointer and keyboard actions via
documented CoreGraphics `CGEvent` APIs. Every synthesized event is stamped with
`CGEventField.eventSourceUserData = 0x4D55_5354_4552_4452`. `DriveKillSwitchMonitor` watches global
and local mouse movement (`> 6 pt`), clicks, key presses, and double-Escape, ignoring events with
that tag. The instant real human input arrives, `triggerDriveKillSwitch` halts `DriveSessionGuard`,
releases every held mouse button and modifier key on every exit path, drops all queued events,
disarms every armed action, cancels the active Live turn, and pauses Drive so Muster never fights
the person for the cursor.

The kill-switch covers the whole time Drive is engaged (`AppModel.driveEngagement`): while a step
runs or waits its turn, between the steps of one turn, and while an action is armed. While one is
armed, moving the pointer alone does not count, since the person has just pressed Arm and is about to
make the gesture; a click or a key in another app does. Movement is the
distance human events report, added up, so a slow hand counts and Muster's own movement never does.
Stopping Drive also discards steps that were still waiting; resuming never revives them.
After taking control, pressing Resume or asking aloud for something new gives Drive back; the end of
a sentence that began before does not. While an
approval card waits between steps, the pointer is free so the person can answer it.

**Drive never acts on Muster itself.** A teammate that could press Allow on its own card would have
no approvals at all, so clicks, drags and keys are refused when Muster is frontmost, when one of its
windows is under the pointer, or when one has the keyboard. Any Drive event that still reaches a
Muster window is dropped there.

**Drive does not act in terminals** unless the teammate has full access. Typing there would run
commands outside the sandbox and without a card; `run_command` is the way (ADR 0006). Muster knows
terminals by app, so a terminal inside an editor is not covered.

**The person arms what can leave the Mac.** A click, a shortcut or a send that a teammate asks to arm
waits in the capsule until the person presses Arm, and they are shown it again if it changed
meanwhile. Opening an app or a page and keys that only move around are armed at once.

**Model-accessible `open_app`, `open_url`, and Drive tools scoped strictly to Full Live.** Inside
an active, unmuted, non-handover Full Live / Drive session, the teammate's brain (and opted-in
Gemini Live / OpenAI Realtime transport) may invoke `open_app` (verified installed `.app` bundles
via `NSWorkspace`), `open_url` (public `https://` URLs only; non-HTTPS, loopback, credentials, and
shell syntax still rejected), `drive_move`, `drive_click`, `drive_drag`, `drive_scroll`,
`drive_type`, `drive_key`, `capture_screen_frame`, and `arm_trigger_action`/`disarm_trigger_action`.
Full Live's per-session opt-in also covers non-sensitive `look_at_app` reads across turns in that
session without repeating a read card on every spoken request, and routes `click_in_app`,
`type_in_app`, and `press_keys` against verified AX control bounds through the same guarded
physical Drive sink (enforcing kill-switch, self-protection, terminal guard, and sensitive-control
handover); password managers, Keychain, SecurityAgent, focused secure fields, `hand_over`, and
kill-switch pauses still refuse or ask.
Every call re-validates session ID, generation, mute state, handover state, sensitive-app filter,
and kill-switch state before execution.

**Privacy-gated multimodal streaming (screen + optional camera).** Continuous screen capture
(`ScreenCaptureKit`, 1–3 fps JPEG, validated `0xFF 0xD8 0xFF`, `<= 150 KB`) and optional camera
capture (`AVCaptureSession`, 1–2 fps JPEG, `<= 100 KB`) stay strictly in memory (never written to
disk or `state.json`). `LiveSensitiveAppFilter` automatically pauses both streams and Drive input
whenever a password manager, Keychain, SecurityAgent, or focused secure field is active, and
re-validates capture tokens before and after capture so in-flight frames are dropped on any state
transition. Every
screen frame, whether streamed, attached to a turn or asked for by a tool, goes through one capture
path that checks before and after, drops the frame if its masks cannot be painted, and leaves every
window of a password manager out of the image even when another app is frontmost. A focused secure
field counts when Accessibility reports one or when macOS says an app has turned on secure keyboard
input, so an app that keeps it on (a terminal with Secure Keyboard Entry) also pauses Full Live. On Gemini Live, screen and camera frames stream over `realtimeInput.mediaChunks`; on
OpenAI Realtime, whose tool results carry no pictures, the teammate is told it cannot see the screen; on Anthropic and other vision-capable
brains, fresh ephemeral `TurnImage` frames attach to the Live turn without persisting.

**Permanent sensor visibility.** While Full Live runs, the floating capsule and Notch Island
visibly indicate every active sensor (Mic, Screen, Camera, Drive, Triggers). Hiding or closing the
control UI stops Full Live immediately and releases every capture device and socket.

**Real-time local triggers and explicit Armed actions.** Sound (`SoundAnalysis` finger snap) and
hand-pose (`Vision` `VNDetectHumanHandPoseRequest`) detection run locally on the Mac. An **armed
action** (`LiveArmedAction`) is explicit, single-shot, bounded by a short TTL (default 120 s),
shown in the Live capsule with exact target and a one-click `Disarm` button, and immediately
cleared on kill-switch, stop, mute, handover, sensitive app, or close. External actions (such as
sending a prepared draft on a finger snap) execute only when `allowArmedExternalActions == true`
and the person explicitly armed that exact action during the current Full Live session; password,
Keychain, and payment handover rules (ADR 0025) are never bypassed.

The screen shown is the display with the frontmost app's window, and coordinates always refer to the
last frame the teammate was given.

The capsule shows what an armed action does in words Muster writes from the action itself (the
recipients of an email, the keys, the point); the teammate's own title comes second. A click or a
shortcut may press Send as well as anything else, so arming one needs `allowArmedExternalActions`
too; only keys that move around (arrows, Tab, Escape, Home, End, Page Up/Down) do not.

A Drive step takes a lease on the desktop, not a desktop session, so it never replaces the
teammate's session or ends its handover. Muting stops Drive and disarms.

**Reconciliation with prior ADRs:**
- **ADR 0006 & ADR 0024:** Amended strictly for explicit per-session Full Live / Drive and
  explicitly armed trigger actions. Outside Full Live / Drive, per-step approval cards and external
  action approvals remain mandatory.
- **ADR 0025:** Unchanged and reinforced: `hand_over`, password managers, Keychain, and secure
  fields immediately pause/revoke all Full Live permissions, streams, Drive input, and armed actions.
- **ADR 0058 & ADR 0059:** `Drive` transitions from unavailable stub to guarded `CGEvent`
  implementation strictly behind `allowFullLiveDrive` + all five `DrivePreconditions` + physical
  kill-switch. `Guide`, `Preview`, and `Background` remain unchanged.
- **ADR 0060:** Standard Live (`allowFullLiveDrive == false`) retains every ADR 0060 restriction
  unchanged.
