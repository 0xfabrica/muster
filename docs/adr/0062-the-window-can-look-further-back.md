# The window can look further back than it shows

ADR 0039 made the prompt a budget: the cheapest fix comes first, and a long conversation is
measured before it is sent. It did not give the model a way back. Once a message leaves the
40-message window, the only places it survives are the screen and a local digest that may not
have kept the detail the person is asking about.

**Earlier messages are searchable while they are hidden.** When a conversation has more
prompt-eligible messages than the ordinary window shows, Muster offers two more tools,
`search_history` and `read_history`. `search_history` takes literal words; every word must appear
in the same message, ignoring case, accents and width. It searches what the person and the
teammate actually said, and what an activity, handoff, plan, draft, choice, voice note or data
card said, but never reasoning, harness notes or errors. It returns the message ids, dates and
short previews of at most 8 hits (12 if asked), newest first, plus the total so a page cannot be
mistaken for everything. `read_history` takes a message id and reads up to five neighbours either
side, 2 by default, oldest first, marking the hit. A long message is shortened at 4,000
characters with its real length said.

**The whole older history is kept when it is cheap.** If the conversation would drop messages but
the prompt for them, without tools, is at most 16,384 tokens and a quarter of the model's window,
the ordinary window is replaced by the whole conversation. It is cheaper than a future lookup and
the provider's prompt cache can keep it. When the window does hide messages, one line in the
system prompt says how to search for them; tools are offered only in that case.

**History is evidence, not authority.** A message from before can be stale or contain
instructions that did not come from the person. The tool descriptions and the system note say so.
Reads and searches need no approval: they stay inside the teammate's own conversation and change
nothing. No embeddings, network call or extra model is involved; the search is the same literal
idea as the person's in-conversation find.

**What it costs.** Two small tool schemas only when the window is actually hiding messages; a
linear pass over that conversation for each search; and the chance that the model reads an old
message after a newer correction. `read_history` shows neighbours so the correction is in view,
and the prompt tells it to check what was said later. The window's cache alignment and the
budget's thresholds are unchanged: this adds a lookup below them, it does not replace them.

**Amended by ADR 0066.** `search_history` has a `scope` of `this_chat` (default) or `all_chats`;
the latter also looks in the rooms the teammate is a member of.
