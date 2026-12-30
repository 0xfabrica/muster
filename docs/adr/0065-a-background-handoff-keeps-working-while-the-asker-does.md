# A background handoff keeps working while the asker does

ADR 0004 runs `ask_teammate` inside the asker's turn: the asker waits for the answer as a tool
result. That is right for a question the next step depends on, but it makes a teammate's long piece
of work block everything else the asker could do meanwhile, and it hides the teammate's progress
until the whole answer is in.

**`ask_teammate` can take `background: true`.** The card and the teammate's message are made at
once and the call returns a receipt with a handoff id, so the asker's turn goes on. The teammate
works in its own `respond` at depth one, with the same brain, instructions, memory and fences as a
foreground handoff. On completion its card gets the reply, the outcome and the failure exactly as
before. At most four background handoffs can run at once; they are only offered in the teammate's
own chat (depth zero), so a handoff cannot start one from inside a handoff. Further handoffs from
the teammate keep the existing depth limit.

**The answer comes back as a normal message.** Once the teammate finishes, the asker's chat gets a
message from the teammate beginning "Background handoff result from …", carrying the whole answer
(or that the model failed, or that the person kept the answer back). It is appended to the
conversation. If the asker is still answering, it joins the next step through the same steering
path as a message typed mid-answer; if the asker is idle, one answer is started to read it. The
asker is told never to claim the result before it arrives. A target that holds its work still asks
the person to pass its answer on first (ADR 0028); only a pass delivers the message. The outcome
carries the same note as a foreground handoff, so a decision that is the person's stays theirs.

**One request starts at most eight.** Each answer wakes its asker, which could start another
handoff, and so on with nobody watching. The count belongs to the last message that is not a
teammate's; a new one from the person, a routine's run or a check-in starts it again. Past the
limit the call is refused and the asker is told to report with what it has.

**`stop_handoff` cancels one.** It takes the handoff id the call returned, accepts a unique prefix,
and only works for a handoff the caller started. The teammate's task is cancelled, its card becomes
failed with "Stopped by you.", and nothing is delivered to the asker. Stopping either teammate also
cancels every background handoff they are part of, also one whose answer is held, and never wakes
the asker. `stop` and deleting a teammate clear the rest of
the state as before.

**What it costs, and what it does not do.** A background handoff is in memory: it does not survive
Muster quitting (unlike an approval card, ADR 0064), and the teammate's conversation then still
has the message and the unreplied card. The card in the asker's chat is the handoff; the result
message is what the asker reacts to. Nothing about permissions widens: the teammate's own approval
cards still wait for the person, and an approval in the asker's chat is still the asker's own.
