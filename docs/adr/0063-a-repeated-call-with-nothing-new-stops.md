# A repeated call that keeps giving the same answer stops

ADR 0033 made the harness notice a repeated tool call: it reminds the model at three and at five
calls with the same arguments. A reminder is all it was. A model that ignores both can spend a
whole step budget, and for a project answer the whole 48-step cap, asking the same question and
being told the same thing.

**After six identical calls with the same answer, the answer ends.** `RepeatTracker` now sees each
result as well as each call. A call signature is the tool name and canonical JSON arguments; the
answer gets a process-stable fingerprint. Six consecutive calls with the same signature whose
fingerprint has not changed since the last one stop the answer with one plain assistant message:
what was called, how many times, and that nothing changed. The message is a normal saved reply
and the model is not asked another question. The returned answer from a handoff includes it, so
the asker does not mistake a stopped helper for a finished one.

**A changing answer is progress.** If the same call returns something new, the identical-call
guard does not fire: polling a build, waiting for a page or reading a growing file is real work.
Each new answer starts the count again. Arguments that differ only by digits are a sequence too
(chunks, pages, numbered files): that shape stops only after 25 consecutive calls with one same
answer, so reading fifty different pages is never cut short. The old reminders at three and
five still go out, in the same words as before. Calls that talk to the person or change the
conversation (`ask_teammate`, `ask_choices`, `update_plan`, `remember`, `forget`) are never
counted: their repeats are the person's own decisions. The trackers live for one answer, in
memory, and are never saved.

**What it costs.** A legitimate long poll of an unchanged value stops after six calls instead of
at the step cap; the model is told, in the reply, to ask for another approach. A tool that
returns the same short text for genuinely different names (a list of eight empty directories) is
not stopped by the identical guard, because the signature must match exactly. The budget tests
that used to reach 16 or 48 steps with one call now vary the path: a harness that stops a loop
cannot also be tested by relying on it to keep looping.
