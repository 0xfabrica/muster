# A handoff says how it ended

Idea taken from a published research prototype of a proactive coding agent (MIT;
github.com/deepseek-ai/dsh-superagent-prototype): a worker ends with a structured state, not just a
report, and a question only a person can answer travels as its own field instead of hiding in
prose. Restated for Muster's handoffs (ADR 0004); nothing of its code or prompts is used.

A handoff answer was free text. The lead had to guess from it whether Fleet finished, gave up or
was waiting on the person, and a question meant for the person could end up answered by the lead,
or lost inside a longer reply.

**One last line, read by the harness.** The message to the teammate carries a harness note asking
it to end with exactly one of `Outcome: done`, `unfinished`, `blocked`, `needs decision` or
`nothing to do`, with what remains, what is missing, the question, or why. `HandoffOutcome.split`
takes that line off the answer and stores it on the handoff. Bold or code around it is tolerated;
anything else is not an outcome, and the answer comes back whole, as before. The line costs a few
tokens, works on every brain, and is stored as text like the rest of a handoff, so it survives a
change of brain (ADR 0004 for why handoffs are not tool-call history).

We did not add a `report_outcome` tool. A tool would be stricter, but it would cost a step, would
need to work in every brain's tool format, and a teammate that forgets it is in the same place as
one that forgets the line.

**Out of steps is unfinished**, whatever the teammate meant to write: the step limit's note
(ADR 0033) wins over the line.

**What the lead is told.** The tool result is the answer plus `[Outcome: …]`. For needs decision the
harness adds that only the person can decide, so the lead puts the question to them as it is and
does not decide it or ask again; for blocked, that it tells the person what is missing and does not
work around it.

**What the person sees.** Done shows nothing new: a healthy answer takes no space. Otherwise the
card names the outcome where the hover arrow was ("Unfinished", "Blocked", "Needs your decision",
"Nothing to do"), with an amber dot when the person is the one who can move it on, and the question
or what is missing sits under the reply, never cut by its line limit. A chain with such a card stays
open and shows that card whole, as it does for an answer on hold. A kept-back answer shows none of
it. `swift run MusterSnapshot x.png --outcome` draws it.
