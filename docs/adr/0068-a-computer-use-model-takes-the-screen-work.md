# A computer-use model takes the screen work

One brain per teammate is the rule (ADR 0002); it is the brain that reads the instructions, calls
the tools and answers. Some of those brains cannot see a screenshot, and some that can are better
spent on something else. A teammate can now name a second brain for the screen and hand it a
concrete goal.

**A per-teammate computer-use model.** `Agent.computerProviderID` and `Agent.computerModel` are
optional; nil means the teammate's own brain. The teammate panel's **On screen** group picks a
provider that sees pictures and uses Muster's tools, so not a local coding tool (its preferred model is put in `computerModel`); choosing **Same as
its brain** clears both. The fields are decoded with defaults, so older state files still open.

**`enter_computer_mode(goal)` is the one way in.** The tool is offered only when the teammate has a
computer-use model, Other apps is on, and the teammate's brain uses Muster's tools. It answers
as the same teammate with the computer-use brain, adds a harness note with the goal
and the computer-mode rules, and runs the ordinary harness at `depth + 1` on the same chat and
conversation. The answer uses only `AppModel.computerTools` (`list_open_apps`, `look_at_app`,
`capture_window`, `point_at_control`, `preview_action`, `click_in_app`, `type_in_app`, `press_keys`,
`hand_over`): no commands, files, connectors, handoffs or scratchpad. Handoffs are not offered
inside this mode, so the depth limit still holds. The switch is
kept in memory for that answer only (`computerModes`); the saved teammate never changes, so a quit
or an edit meanwhile cannot leave it on the wrong brain. The summary goes back to the main brain as
the tool result.

**What stays true.** This is the same harness: approvals, the step budgets, the history window,
the loop guard and the fences all apply, and the computer-use brain cannot widen them. It sees
the same conversation and the goal note; its answer messages stay in the chat as part of the
conversation. Usage from this nested answer is recorded with the existing handoff kind. If the
teammate has no screen model, Other apps is off, its provider has no key or a goal is missing,
the tool explains that in its result and nothing changes. A missing key does not touch the
conversation.

**What it is not.** It does not silently choose a different model for the whole chat, it does not
bypass the per-app approvals, and it cannot start another computer mode from inside one. The
provider picker in the teammate panel uses the provider's preferred model; a different model can
be set in the state for now. The two extra fields are all that is stored.
