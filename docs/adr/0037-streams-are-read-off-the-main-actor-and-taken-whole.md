# Streams are read off the main actor and taken whole

ADR 0036 painted streamed words in batches, about twenty times a second. Replies still crept in
long after the provider had sent them, worse in longer chats and longer answers.

Measured with `MusterSnapshot --stream-bench`: a provider that sends 1,200 words in 5.5 s took
30 to 80 s to land in the real window, and 5.9 s with no window. The reader on the main actor
took one piece per hop; every hop let the window draw; a draw that took a while left the next
pieces waiting. The window was throttling the stream.

So a reply is read through `Coalesced`: a detached task drains the provider into a locked queue,
joining words into one `.text` and keeping tool calls and thinking in order. The main actor
takes everything waiting each time it comes back, without suspending when something is there.
A slow draw now means bigger pieces, not a backlog, and the answer ends when the provider ends.
Words are still handed over at most every 50 ms, so a fast reader does not draw per token.

After: the same 1,200 words in 12 to 14 s (one huge block re-measured per draw is the rest), and
a 250-word reply in 1.56 s with the window against 1.43 s without it. Finished messages are also
parsed once (`RenderCache`) and unchanged bubbles skip their draw (`.equatable()`).

`MUSTER_LIVE_STATE=1 ./scripts/test.sh --filter LiveLatencyTests` times a real chat, room and
first question on a copy of the person's state and keys; `MUSTER_LIVE_PROJECT` points the
teammate at a copy of its project, never the original.

A sample of the live app while a reply "stuck" showed the rest: half of the main thread waiting
on the window server in `RB::SharedSurfaceGroup::add_subsurface`, one round trip per animated
face per frame, with the working teammate's face in four places at once. So every face in the
window sits still unless its teammate works or the pointer is near, and a moving face draws at
12 frames a second. The window went from 30% CPU to 0% at rest.

Then long conversations and teammates at work, measured with `MusterSnapshot --idle-bench`
(CPU of the open window over five seconds). Faces in chats and rooms no longer follow the
pointer; only a teammate at work moves. A chat or room draws its latest 60 messages, with Show
earlier for more. Typing dots and the working bubble draw in fixed-size canvases, so their
frames repaint the dots and never lay the conversation out again. At rest: 0% with 300 messages,
in a room and in the library. With a teammate at work: 14% in a room, from 25%.

Later, a room at work had crept to 77% of a core in `--idle-bench --room --working`. The room's
header chose between three chip layouts with `ViewThatFits`, which measures every candidate
whenever anything inside changes, and the speaker's level bars changed 20 times a second, as
views whose heights moved. The bars are now a fixed-size canvas, and the choosing happens hidden
with still chips while the live ones sit over it: 11.6%. Keep moving things out of
`ViewThatFits`, and out of anything whose layout depends on its children.

Even hidden, it kept a room from finishing: with a reply streaming into the thread, the window
laid itself out again and again and never came back to the run loop (`--stream-bench --room` hung
for good). The header now reads the width left for the chips and works out from the text's width
which layout fits; nothing is laid out to find out, and nothing the chips do lays the header out.

**The state is watched in parts.** `AppModel.state` is one value, but views watch it in three parts:
conversations, rooms and the rest. The accessors (`agents`, `messages(for:)`, `rooms`…) watch only
their part, and the edits a stream makes (`append`, `updateMessage`, `updateRoom`) announce only
theirs, so a reply streaming in no longer redraws the window around it: in a 1,200-word stream the
sidebar, the header, the composer's footer and their menus are drawn 4 times instead of once per
piece. Reading or writing `state` whole still watches and announces all three. The stand-ins are
`Int`, not `Void`: key paths to empty properties at one offset compare equal, and the parts merged.

**Later (2026-11-06): the interval holds for a quick reader too.** The 50 ms interval only
delayed waking a reader that was waiting; a reader back early found words in the queue and took
them at once. Once the window drew quickly (ADR 0050), it came back for every few words, about
100 times a second, and each redrew the chat: about a core while a reply streamed. Words alone now
wait out the interval whoever asks; anything else, and the end, still go at once. The same reply:
7,723 view bodies drawn before, 1,491 after; 87% of a core to 44% on a visible window.

**Later still: a streaming reply's words are its own.** While a step streams, the words gather in
the reply's `LiveText`, which its bubble alone watches; the conversation takes them once, when the
stream ends, fails or stops, before anything reads the reply. Written into the conversation piece
by piece, each piece made the chat build every row again. The same reply: 1,491 view bodies to
1,009, and 24.5 to 19.1 G instructions on a visible window.
