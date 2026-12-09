# Memory is a list of short facts, written by tools and read in every prompt

Teammates remember by calling `remember(fact, share_with_crew)` and `forget(fact)`. Facts live in
`state.json` next to everything else, owned by one teammate or shared with the crew (`ownerID` nil).
Every chat and room prompt carries the teammate's own facts and the crew's, up to 60 of each, while
conversations send only their last 40 messages.

We chose explicit facts over two alternatives:
- **Embeddings or summaries.** They are hard to inspect and harder to correct.
- **An automatic extraction pass after each turn.** It costs an extra model call per turn and
  writes things nobody asked for.

With explicit facts, the person sees every "Remembered: …" line in the chat and can edit, share or
delete any fact from the memory panel. Teammates are told not to keep passwords, keys or card numbers.
