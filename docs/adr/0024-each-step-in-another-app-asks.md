# Each step in another app asks, and uses up its look

Computer use now acts: `click_in_app`, `type_in_app` and `press_keys`, through `agent-desktop`'s
`click`, `type` and `press`. Never `--headed`: the tool acts through accessibility, so the
pointer does not move and nothing the person types is interrupted. Blocked shortcuts stay
blocked; Muster never passes `--force`.

**Every step is a card with Run or Deny**, like a command (ADR 0006). The card names the control
the way the look described it, "Click button “Reload”", not the ref, so the person can judge it
without reading the outline. There is no "allow for this answer" for steps: a look can be
trusted for an app, a step cannot.

**Refs are Muster's to resolve.** The tool's refs carry the snapshot they came from
(`@s8f3k2p9:e8`). The model sees only the short `e8`; Muster keeps the latest look per teammate
and app and qualifies the ref. A ref that is not in that look is refused before any card.

**A step uses up the look.** Whatever the answer, a click or a key can change the window, so the
next step needs a new look. The look itself is already allowed for the answer, so this costs a
tool call, not another question. The tool sometimes cannot confirm an effect; the result says so
and asks for a look.

**Typing is not for secrets.** The tool's description tells the teammate never to type a password
or a card number. The next step on the roadmap is a card that hands the app to the person for
those, and the vault after it.

**Amendment ([ADR 0058](0058-other-apps-sessions-modes-and-native-migration.md)).** In the legacy
chat path, `press_keys` checks key syntax and asks approval without requiring a prior `look_at_app`.
In the new session-bound Other apps path, *every* operation — including shortcuts (`press_keys`) —
requires a fresh observation of the verified target window, consumes that observation on approval or
denial, and binds the approval to the exact session, target, snapshot generation, operation and
payload digest. `Guide` and `Preview` modes allow zero mutations across all tools at dispatch. Every
executed step still requires explicit approval.

**Amendment ([ADR 0059](0059-experimental-drive-physical-input.md)).** The physical-input
restriction is revisited exclusively for experimental **Drive** mode: disabled by default, never an
automatic fallback from Background, gated behind per-session opt-in, exclusive desktop ownership,
visible status, armed stop controls, per-event foreground validation and guaranteed modifier/button
cleanup on every exit path. All approval cards and handover rules remain intact.
