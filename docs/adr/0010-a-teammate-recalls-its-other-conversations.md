# A teammate recalls its own other conversations

A teammate is one character in several places: its private chat with the person, and every room it
sits in. Until now each place had its own history, so a teammate asked in a room "do you remember
what we talked about in private yesterday?" honestly said no. People expect the opposite.

**What it recalls.** When a teammate speaks in a room, its system prompt carries the last 12
messages of its private chat with the person. When it speaks in private (or answers a handoff), it
carries the last 12 messages of each room it is a member of, up to the 3 most recently active. Each
line has its date and time and is cut at 280 characters, and the prompt opens with today's date, so
"yesterday" and "on Friday" resolve.

**What it never recalls.** Another teammate's private chat, and rooms it is not in. A teammate knows
what it said and heard, nothing more; that keeps the mixed-crew model honest (ADR 0004) and means
adding someone to a room does not hand them other people's conversations.

**Privacy in rooms.** A private chat recalled in a room is still the teammate's to quote, and
everyone in the room reads what it says. The prompt tells it so. The person controls this the same
way they would with a colleague: by what they put in the private chat, and by who is in the room.

**Why not memory.** ADR 0007's memories are facts the teammate chose to keep. Recall is the raw
recent thread, so nothing has to be remembered on purpose for "what did we say yesterday" to work.
It is bounded and recent by design: anything older than the window belongs in a memory.

**Why not retrieval.** Embeddings and search over every past message would find more but add a
dependency, a store and a ranking step to every turn. The window covers the question people actually
ask. If it proves too small, a `search_conversations` tool is the next step, not a bigger prompt.
