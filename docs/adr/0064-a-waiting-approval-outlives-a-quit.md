# A waiting approval outlives a quit

ADR 0006 and ADR 0055 made Muster honest about quitting: a card that was waiting was marked
"Interrupted when Muster quit." at the next launch, and the teammate had to be asked again from
scratch. That is safe but wasteful for the commonest human wait: the model's step is fully planned,
the person only has not answered yet.

**A waiting card is not an interrupted step.** A `PendingApprovalRecord` (card id, teammate, the
tool call exactly as the model wrote it, and when it was recorded) is saved when a depth-zero
teammate shows an approval card, and removed when the card is answered in the same process. On the
next launch, `AppState.migrated()` leaves a `.waiting` activity waiting when a record still matches
its id. A queued approval matches a running card for the same teammate. Other waiting or running
steps become interrupted, and unmatched records are dropped. The UI therefore sees an ordinary waiting card, and `isWaitingForApproval` and
`pendingApproval(of:)` consult the saved records as well as the in-memory continuations.

**The answer is a one-time approval for that exact call.** With no continuation left to resume,
`resolveApproval` marks the card answered and starts an answer without adding a new user message.
It stores one harness note: the call's name and its arguments, that the person said yes (or no)
after a restart, and what to do. For a yes, the model is asked to call the same tool with exactly
those arguments again. `showCard` accepts that call without a second card only when the name and
canonical JSON arguments equal the saved record; the approval is consumed and the saved card is
reused. Any different call, a changed argument, or a different tool shows its own card. A no uses
the normal denial wording and does not set a one-time approval. If the teammate is answering
something else, the person's answer waits until it is free, one card at a time. Stopping or
finishing the answer clears whatever is left, so no old yes can leak into a later turn, and a card
whose call never came says "Not run" instead of staying as if it were running.

**A yes can wait through another quit.** When a teammate is busy, the answered card appears as
running and its record gains a `queuedAt` timestamp. On launch Muster resumes these answers in
queue order. Before asking the model to continue, Muster removes the queued approval and writes
the state to disk. If the write fails, the action stays blocked. Stopping the teammate discards
its queue. Recovery from a daily backup discards queued approvals because their actions may
already have run since the backup was made.

**Limits, said plainly.** This is not a replay of the exact provider request: the next model step
is fresh and may choose another approach; the old approval is only spent on the same call. Only a
depth-zero approval is saved; a held handoff and a handoff's own substep still go back to
"interrupted" as ADR 0055 says. So does a card for another app's
window (ADR 0058): it approves a control in a look that no longer exists after a relaunch. The call's arguments are stored beside the card's subject in
`state.json`, so they get the same rule as every message: no passwords, keys or card numbers.

**A yes is for one destination (2026-12-30).** The record also keeps where the call was going to
run. If the teammate works somewhere else by the time the person answers, or that workspace is gone
or moved, the card says it did not run and no answer starts (ADR 0075). Records saved before this
are for this Mac.

**And for one folder.** On this Mac the record keeps the folder the teammate worked in. With another
project chosen since, or the project gone, the card says it did not run. A record saved before the
folder was kept cannot show which one it was for, so its yes does not count either, and the step has to
be asked again.

**Not in a remote workspace.** A step there is approved for a connection, which ends with the quit. Its card
says that it did not run (ADR 0077).

**On a server the step itself is kept (2026-12-30).** A card there waits with the exact step it showed, and a yes does that step without asking
the model to call it again (ADR 0078).
