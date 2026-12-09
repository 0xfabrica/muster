# Turns survive hiccups and take new messages

Ideas taken from DeepSeek Harness's published architecture notes (MIT; github.com/deepseek-ai/
deepseek-harness): typed request failures with bounded recovery, retention that reports what it
dropped, and delivering a message into a running turn. Their code is TypeScript built on a plugin
kernel; nothing of it is used here, only the decisions, restated for Muster's harness.

**Failures are classified once.** `ProviderProblem` reads a failed call (HTTP status and wording,
URL errors) as unauthorized, rate limited, overloaded, context too long, unknown model, offline,
timed out, or other. The harness decides with it and the person reads its message, which names the
next step ("Check it in Settings → Brains") instead of a raw status line.

**Passing problems retry quietly, twice.** Rate limits, 5xx, a dropped connection and timeouts are
tried again after 1 s and 3 s, but only when the failed call produced nothing: no text shown, no
tool asked for. Anything the person already saw is never repeated behind their back.

**An overflowing conversation is trimmed and tried once.** When the provider says the context is
too long, the turn keeps its instructions and the newer half of the conversation, starting at a
message from the person so no tool result loses its call, shortens long tool output, and tries
again once. If it still does not fit, the person is told to clear or start over.

**Long output keeps its head and tail.** Connector results and attached files over their limit keep
the start and the end, with the exact number of characters left out in between; errors and totals
tend to sit at the end, which a head-only cut lost.

**Writing mid-answer joins the next step.** A message sent while a teammate is answering is saved
at once and handed to the teammate at its next step (between tool calls), or answered right after
if the teammate had already finished thinking. Stop clears what was waiting. Rooms keep their own
turn-taking (ADR 0005) and do not queue.
