# Teammates hand work to each other through one tool, inside the asker's turn

**Amended by ADR 0065.** `ask_teammate` also takes `background: true`: the card and the
teammate's message wait for no one, the asker goes on, and the answer arrives later as a message.
Starting a handoff still goes through this one tool; `stop_handoff` only cancels one already
started.

A teammate talks to another by calling `ask_teammate(teammate, message)`, a standard function tool
that every supported provider understands. The harness runs the other teammate right there, on its
own brain and with its own memory, and feeds the answer back as the tool result, so the crew can mix
models (Opus asking GPT asking DeepSeek) without any shared protocol beyond chat completions.

Rules that keep it bounded: handoffs go at most two deep (`AppModel.maxHandoffDepth`), a teammate
gets six model calls per answer (`maxRounds`), and a teammate that is already busy says so instead
of being interrupted.

**Stored as text.** Tool calls exist only while a turn runs. The conversation stores a handoff card
in the asker's history and a signed message in the teammate's history, and both are replayed to
models as plain text. The reason: provider-specific tool-call histories (ids, ordering rules) do not
survive switching a teammate to another brain.

**Not rooms.** Rooms, where several teammates share one thread, are a separate feature still to come.

**Several at once.** When one step asks more than one teammate, those handoffs run at the same time,
each on its own brain, and each card fills in as its teammate finishes; the asker reads the answers
in the order it asked. Other tools in the step still run one after another, since each may wait for
the person. The limits above hold for every handoff, and stopping the asker stops them all. In its
answer the asker gives one line per teammate starting with `@Name`, which the chat shows in that
teammate's color.
