# Experimental Drive: guarded physical input behind per-session opt-in

ADR 0024 prohibited physical pointer and keyboard input (`--headed`) so Other apps steps never move
the person's cursor or interrupt their typing. Some macOS apps (custom canvases, graphics tools and
incomplete Accessibility trees) ignore `AXPress` and editable `AXValue` entirely. This decision
revisits ADR 0024 strictly for an experimental **Drive** mode, keeping physical input off by default
and unavailable unless all safety preconditions hold.

**Disabled by default; never an automatic fallback.** Drive is off in every install and never
selected automatically when `Background` fails or cannot verify a control. Enabling it requires both
an explicit experimental flag and per-session opt-in for one foreground session.

**Five mandatory preconditions before any event posts.** `DriveSessionGuard` refuses to start or
post input unless all five are true:
1. Experimental Drive is explicitly enabled (and remains unavailable in production builds until live
   interruption is verified on macOS hardware).
2. Per-session opt-in was granted for this specific session.
3. Exclusive desktop ownership is held through `DesktopCoordinator`, blocking all concurrent desktop
   work by any other teammate.
4. Visible on-screen Drive status is active.
5. Stop controls (visible Stop and double Escape) are armed.

**Foreground validation and immediate interruption.** Before every individual event in a sequence,
Drive validates that the foreground app instance and window still match the bound target and that
Accessibility permission is still granted. Any human pointer or keyboard input, unexpected focus
change, system sleep, screen lock, permission loss or emergency stop immediately halts the sequence,
discards all remaining queued events and releases every held mouse button and modifier key on every
exit path. All approval cards (ADR 0024) and secret handover rules (ADR 0025) stay unchanged.

**Amendment (ADR 0061):** [ADR 0061](0061-full-live-drive-multimodal-and-triggers.md) activates a
real `CGEvent`-backed Drive sink strictly inside an explicit per-session **Full Live / Drive**
opt-in, preserving all five preconditions above, synthetic-event tagging, instant human kill-switch,
and held-input cleanup while keeping Drive off by default everywhere else.
