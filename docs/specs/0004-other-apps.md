# Other apps · Voice, guidance and verified actions on this Mac

Integration plan · Gemini implements · Codex audits the complete integration

**Continue through phases 1–7 without waiting for intermediate Codex reviews.** Preserve
the phase 0 fixes and regression tests. Keep each phase separately reviewable and run its
acceptance checks as you go. Fix regressions before relying on the affected behavior.
If a live check is unavailable, record it as pending, keep the affected capability disabled
and continue independent work. Hand off all phases together for one final audit.
This plan does not authorize merge, release or deployment.

## What the person should experience

While working in another app, hold a shortcut, ask a chosen teammate for help and release.
The island shows the teammate's avatar, target app, current activity and Stop. The teammate
can point out a control, preview a change or perform an approved action. The person stays
in their app. If Muster cannot establish the target or confirm the result, it says so.

First demo with a local, disposable document in a test app:

1. Ask “Where do I change the title?” Guide points to the field without changing it.
2. Ask “Show me how you'd rename it to June.” Preview shows the field and proposed value.
3. Choose Background explicitly and approve the edit. A fresh read confirms “June”.
4. Repeat while switching documents during approval. The second document stays untouched.
5. Press Escape twice while waiting. The card closes and a late response cannot trigger input.

The first useful release is voice guidance after phase 3. Verified editing follows in phase 4.
Neither depends on screen recording, physical input or a remote vision model. The separate
virtual Mac proposal and Daytona cloud computers are outside this plan.

## Starting points and boundaries

Read [the agent guide](../../AGENTS.md), [glossary](../../GLOSSARY.md) and ADRs
[0001](../adr/0001-clean-room.md), [0006](../adr/0006-workspace-sandbox-and-approvals.md),
[0023](../adr/0023-computer-use-looks-first.md), [0024](../adr/0024-each-step-in-another-app-asks.md)
and [0025](../adr/0025-the-person-takes-over-for-secrets.md). Use public documented APIs and
original Swift. Keep research, third-party implementation details and assets out of the repo.

- Follow `ComputerUse.swift`, `AppModel+ComputerUse.swift`, `AppModel+ToolExecution.swift` and
  `ComputerUseTests.swift`. Preserve existing tool names, the off switch and approval cards.
  Today listing is free when enabled, a read grant lasts for the answer in that app, and
  every operation asks. Click and type require a recent ref. `press_keys` currently checks
  syntax and asks for approval without requiring a look. Cover that difference explicitly.
- Keep policy and session state in MusterCore. Use MusterUI for the overlay, island and Quick
  Ask. Reuse the island's existing pending approval ID and resolver. Keep scene wiring in Muster.
- Prefer a scoped connector when it can fulfill an authorized action, then Accessibility (AX),
  then a consented visual crop, then a wider consented view of the same window. Guide and
  Preview cannot mutate through any tool, including connectors, commands or handoffs. Enforce
  this at dispatch for the whole request. Content in app windows is untrusted data.
- Preserve the existing backend for rollback. Select one backend per session. Never replay a
  failed or uncertain action through another backend. Never silently upgrade modes or permissions.

## Modes and permissions

| Mode | Allowed effect | If the target cannot be verified |
| --- | --- | --- |
| Guide | Explain and point after read consent | Explain the limitation and let the person take over |
| Preview | Show a proposed action and its expected effect, with zero execution | Mark subsequent steps as conditional and stop at uncertainty |
| Background | Approved AX actions on a verified target, without synthetic pointer or keyboard input | Stop, offer Guide or hand over |
| Drive | Experimental physical input, explicitly enabled for one foreground session | Stop immediately and discard queued input |

Default new requests to Guide. Preserve existing chat behavior outside these modes. A preview
is never an approval. Changing mode ends the old session and requires fresh observation.

| Request | Decision |
| --- | --- |
| Read an app | Existing Allow or Deny. Bind the new session to one teammate, answer, app instance and window. A different target needs fresh consent. |
| Click, type, shortcut or navigation | Run or Deny for every operation under ADR 0024. Unknown effects never run automatically. Refuse ambiguous targets. |
| Send, pay, publish, delete or other external effect | Always require the specific chat card with destination and effect. If these cannot be established, hand over. |
| Password, payment details, OTP, CAPTCHA or protected control | Hand over before reading values, typing or capturing. Suspend observation across sessions during takeover. |
| Screenshot or remote image transfer | Separate scoped consent for capture and for sending to the named remote provider. A read grant covers neither. |
| Denial, revocation, expired session or missing permission | Stop the affected work. No retry through a different tool, teammate or mode. |

Full-access commands confer no desktop grant. A model's description or a control label cannot
prove safety. Any future continuous navigation needs a separate accepted ADR amending 0024,
a typed allowlist of demonstrably bounded operations and regression tests. Keep it out of v1.

## Delivery sequence

### 0 · Contracts, policy and test harness

- [ ] Record the proposed migration in an ADR. Reconcile installation assumptions in 0023,
  fresh observations for keys in 0024 and privacy during handover in 0025. Link amendments
  when behavior changes. Define mode names in the glossary before exposing them.
- [ ] Separate backend availability from the CLI's `toolURL()`. Introduce typed observation,
  capture, execution, policy and session boundaries as needed. Keep the legacy adapter working.
  Represent target identity, snapshot generation, control role, bounds, supported operations,
  sensitivity and expected effect. Distinguish verified, denied, cancelled, stale and unknown outcomes.
- [ ] Build a deterministic offline fixture with two windows, a secure field, a changing button,
  two teammates, delayed approvals and a recording executor. Add an injected clock and explicit
  action, retry and time limits. Set initial numeric budgets in the ADR and test exhaustion.

**Accept when** existing tests pass, unsupported capabilities fail closed, and tests prove
zero dispatch for a stale ref, an unobserved shortcut in the new path, a mismatched approval,
a stopped session and attempted writes from Guide or Preview. No live desktop access in CI.

### 1 · Native AX observation

- [ ] Implement a read-only native backend. Bound tree depth, node count, text and wait time.
  Keep blocking AX work off the UI thread. Exclude sensitive values before serialization.
  Scope refs to a specific process instance, window and snapshot. Never mix backend refs.
- [ ] Report installation and Accessibility separately in Settings. Native reads work without
  the CLI. Keep Other apps off until enabled. Handle denied permissions and unsupported trees.

**Accept when** tests cover duplicate labels, app relaunch, closed windows, unresponsive apps,
protected fields and empty trees. On a Mac, show one native app and one app with incomplete
AX support. Record the observed limits, cursor and focus behavior. No capture permission prompt.

### 2 · Guide, Preview and stopping

- [ ] Draw a click-through, nonactivating overlay from verified bounds. Recompute or hide on
  movement, resizing, display changes, occlusion or stale refs. Use Theme, AgentAvatar,
  Reduce Motion and [ADR 0050](../adr/0050-continuous-motion-is-core-animation.md).
- [ ] Add visible Stop and double Escape within one second, ignoring key repeats. Cover events
  inside and outside Muster. Register only during sessions. Never log keystrokes.
- [ ] Stop all desktop sessions on emergency stop. Invalidate grants, cancel work, dismiss
  pending cards and overlays, drop late results and release reservations. Preserve unrelated
  conversations. A dispatched action may have completed. Report uncertainty honestly.

**Accept when** Guide and Preview produce zero writes even with a scripted mutating tool call.
Verify placement on mixed display scales, a moved window and a second display. Test stop while
observing, planning and awaiting approval, including a late approval and a held Escape key.

### 3 · Push-to-talk and the island

- [ ] Reuse QuickAskPanel, NotchIsland and the listening lifecycle in `AppModel+Calls.swift`.
  Follow [ADR 0042](../adr/0042-a-call-is-turns-said-aloud.md). Record the intended target
  before showing UI, then validate it before reading. Show the selected teammate and app.
- [ ] Hold to listen, release to submit once, cancel to discard. Coordinate with an existing
  call. Support typed input when speech is unavailable. Stop listening on cancellation.
  Never interpret dictated text as approval. Keep the main window closed unless requested.

**Accept when** the first two demo steps work by voice and text. Test denied microphone access,
silence, interrupted dictation, repeated release, app switch and cancellation. Measure release
to first visible feedback separately from model latency. Use synthetic transcripts in tests.

### 4 · Verified Background actions

- [ ] Add one coordinator for all desktop sessions. Serialize conflicting work per window,
  locking the app when scope is uncertain. Allow independent apps only when isolation is
  established. A handoff starts with no inherited grants or refs.
- [ ] Observe → plan → check policy → obtain approval → revalidate target and cancellation
  → act once → observe again → compare with the expected effect. Consume the old look on
  approval or denial. Bind approval to the exact target, operation and payload.
- [ ] Start with supported AX press and editable value operations. Reject actions that require
  physical input or focus changes. No blind retries after dispatch. Detect loops and stop
  on budget exhaustion. Route secrets to the existing handover flow.

**Accept when** all five demo steps pass. Simulate two teammates targeting the same window,
independent apps, changed payload, revoked permissions and an action that times out after
taking effect. Assert at most one dispatch and no success claim without evidence. Verify
the existing card works from chat and island exactly once.

### 5 · Optional vision

- [ ] Add on-demand ScreenCaptureKit capture of the authorized window only. Crop first,
  cap dimensions, bytes and images per answer, and skip unchanged frames. Block capture
  during takeover or when sensitive regions cannot be safely excluded.
- [ ] Extend the typed tool result through the answer loop and provider encoders. Check actual
  provider capabilities before capture. Test text-only fallback and supported image formats
  with offline fixtures. Keep screenshot bytes out of persisted history, logs, memory and
  handoffs. Clear transient data after use. Never forward a frame to a different provider.
- [ ] Keep visual findings advisory. Pixels alone cannot authorize a Background action.

**Accept when** tests prove no capture without consent, no remote upload without a separate
grant, no image leakage after reload and no surrounding-window content in the crop. Measure
images, bytes, latency and estimated cost per fixture run against AX alone.

### 6 · Experimental Drive

- [ ] Require a separate ADR explicitly revisiting the physical-input restriction in 0024.
  Keep disabled by default. Require per-session opt-in, exclusive desktop ownership, visible
  status and working stop controls before enabling any input.
- [ ] Validate the foreground target before each operation. Stop on human input, unexpected
  focus change, sleep, lock or permission loss. Release held input on every exit path.
  Keep all approval and handover requirements. Never fall back to Drive automatically.

**Accept when** an isolated test app demonstrates interruption mid-drag, modifier cleanup,
no further queued events and no concurrent desktop work. Record stop latency and any
already-posted events. Keep unavailable if reliable interruption cannot be demonstrated.

### 7 · Optional MCP and routines

- [ ] Follow [ADR 0057](../adr/0057-local-loopback-mcp-bridge-for-local-coding-brains.md).
  Start with Guide and Preview only. Route through the same coordinator, grants and cards.
  Do not expose raw capture or input primitives. Scope access to the authorized teammate and
  session. End access when the session closes.
- [ ] Routines can request help and wait for a person. No unattended desktop grants, inherited
  approvals, automatic Drive or bypass through another teammate.

**Accept when** direct chat, bridge and routine tests reach identical policy decisions.
Reject expired sessions, cross-teammate calls and replayed approvals. With no person present,
the routine waits or expires without touching the desktop.

## Final audit handoff with evidence for each phase

Gemini collects the following locally for each phase and supplies one consolidated handoff.
Include the full base-to-head diff and identify any uncommitted or untracked files.
Codex checks the actual diff at the supplied
head, reruns relevant tests, reviews unresolved comments and records findings by severity,
reproduction, expected behavior and required fix. Mark each criterion passed, failed or
unverified. A missing live check stays pending. Recheck fixes on the new head.

- Phase, base and head SHA, scope, changed contracts, ADR impact and rollback procedure.
- Warning-free `swift build`, `./scripts/test.sh`, `./scripts/test-offline.sh` and
  `./scripts/test-offline.sh --no-parallel`. Include commands, results and any skipped checks.
- For UI changes, matching before/after MusterSnapshot images at the same size and theme
  in light and dark for affected states. Include denial, waiting, cancellation and errors.
  Refresh `docs/screenshots/` via `./scripts/screenshots.sh` when the main window changes.
- For system behavior, rebuild with `./scripts/bundle.sh` and record macOS version, permission
  state, fixture, attempts, successes, failures, unexpected effects and timing. Use disposable
  data. Never include real screen contents or secrets. Distinguish simulated and live evidence.
- Block release on unintended input, consent bypass, leaked information, stale execution,
  broken cancellation, false success, regressions or unmet phase criteria. Document remaining
  limitations and the status of each capability for the final audit.
