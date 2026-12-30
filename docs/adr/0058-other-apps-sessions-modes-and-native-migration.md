# Other apps: sessions, modes, budgets and native migration

Muster is moving Other apps from the external `agent-desktop` CLI (ADR 0023) to a native macOS
Accessibility architecture with voice guidance, visual previews and verified actions
([0004-other-apps.md](../specs/0004-other-apps.md)). This decision establishes the contracts,
policy rules, budgets and amendments before any native observation, overlay or execution code ships.

**Backend availability is separate from `toolURL()`.** `DesktopReader` previously equated readiness
with finding the `agent-desktop` binary on disk plus `AXIsProcessTrusted()`. Native backends do not
install a CLI, and future capabilities (window capture, physical input) can be unavailable
independently. Backends now report typed `DesktopAvailability` (`.ready(backend:capabilities:)`,
`.missingTool`, `.missingAccessibilityPermission`, `.unavailable`) and `DesktopCapabilities`.
`AgentDesktop` stays intact and remains the default backend in Phase 0 for rollback. A session picks
one backend when it starts and never replays a failed or uncertain action on another backend.

**Four modes, Guide by default.** Desktop-guided requests run in one of four modes: `Guide`
(explain and point after read consent), `Preview` (show a proposed step and expected effect with
zero execution), `Background` (approved Accessibility actions on a verified target without moving
the pointer or stealing focus), and `Drive` (experimental physical input, explicitly opted into per
foreground session and disabled by default). New desktop-guided requests default to `Guide`;
existing chat behavior outside these modes is unchanged. A `Preview` is never an approval. Changing
mode ends the previous session, discards its observations and grants, and requires fresh observation.

**Zero mutation in Guide and Preview, enforced at dispatch.** Guide and Preview cannot mutate
anything through any tool — including Other apps actions, workspace writes, commands, web reads,
connectors, Daytona cloud computers, Mac or Google app writes, Vault fills, drafts or teammate
handoffs. Enforcement happens at tool dispatch in `AppModel+ToolExecution` using an explicit
read-only allowlist so newly added tools fail closed by default. Window contents are always treated
as untrusted data (ADR 0052).

**Session binding, approvals and outcomes.** Each session binds one teammate, one answer, one
backend, one mode and — on the first consented observation — one target (`appName`, `bundleID`,
`processID`, `windowID`, `title`, optional `documentIdentity`). Switching windows, switching
documents or relaunching the app changes target identity and requires fresh consent. Every
observation carries a snapshot generation (`backend`, `snapshotID`, `sequence`, `capturedAt`), and
each control carries its role, label, bounds, supported operations and sensitivity. Refs are never
mixed across backends. Every approval binds `(approvalID, sessionID, agentID, target, generation,
operation, payloadDigest)` and is single-use: a mismatched, replayed or late approval never
dispatches. Outcomes distinguish `.verified`, `.denied`, `.cancelled`, `.stale`, `.unknown`,
`.handOverRequired`, `.previewed` and `.unsupported`.

**Reconciliation with ADRs 0023, 0024 and 0025.**
- **ADR 0023 (installation):** external CLI installation applies only to the legacy `AgentDesktop`
  adapter, not to native Accessibility backends.
- **ADR 0024 (shortcuts and per-step approval):** the legacy chat path currently validates
  `press_keys` syntax and asks approval without requiring a prior `look_at_app`. In the new
  session-bound path, *every* operation — including shortcuts (`press_keys`) — requires a fresh
  observation of the bound target and consumes it on approval or denial. Every step still asks Run
  or Deny; full-access commands confer no desktop grant, and any future continuous navigation needs
  a separate ADR amending 0024.
- **ADR 0025 (handover privacy):** protected controls (`password`, `payment`, `otp`, `captcha`,
  `protectedControl`) trigger handover before reading values, typing or capturing. During any active
  handover, observation and capture are suspended across *all* desktop sessions, not only the
  calling teammate's cached look.

**Capture and remote vision fail closed.** Window capture sits behind a separate `DesktopCapturer`
contract. Unsupported capture fails closed. Capture consent and remote image transfer consent
(scoped to a named provider) are independent grants; a read grant covers neither.

**Initial numeric budgets.** Enforced via `DesktopBudgets` with an injected clock so tests exhaust
them deterministically without sleeping:

| Limit | Initial value | Behavior on exhaustion |
| --- | --- | --- |
| `maxObservationsPerSession` | `24` | Refuse further observations; stop the desktop loop |
| `maxActionsPerSession` | `12` | Refuse further dispatches; report budget exhausted |
| `maxReadRetries` | `1` | At most one retry on transient read failure before stopping |
| `maxPostDispatchRetries` | `0` | Never blindly retry after dispatch or uncertain outcome |
| `maxSessionDuration` | `300 s` (5 min) | Expire session; invalidate observations and pending approvals |
| `observationMaxAge` | `30 s` | Mark observation `.stale`; require fresh observation before acting |
| `operationTimeout` | `15 s` | Cancel/stop waiting and report uncertainty honestly |
| `maxTreeDepth` | `48` | Bound AX traversal depth (accommodates deep web DOM wrappers) |
| `maxNodeCount` | `2,400` | Bound AX node count (accommodates browser chrome plus live web pages) |
| `maxOutlineCharacters` | `12,000` | Consistent with `DesktopOutput.limit` |
| `maxCaptureImagesPerAnswer` | `4` | Refuse further captures for this answer |
| `maxCaptureDimension` | `1,568 px` | Cap longest edge before encoding |
| `maxCaptureBytes` | `1,500,000 B` | Cap encoded payload size |

**Rollback.** Phase 0 leaves `AgentDesktop` as the default `DesktopReader` and leaves existing chat
flows unchanged when no `DesktopMode` is active on a teammate. Rolling back Phase 0 removes only
the new contract/policy files, the dispatch check in `AppModel+ToolExecution` and this ADR.
