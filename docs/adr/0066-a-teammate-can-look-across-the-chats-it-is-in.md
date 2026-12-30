# A teammate can look across the chats it is in

ADR 0010 already brings the last few lines of a teammate's other chats into its prompt as recall.
That is enough to remember that a conversation exists, not to answer what was decided there: the
lines are recent, capped, and chosen by recency rather than by the question. Meanwhile the only
search the model had was over the conversation in front of it (ADR 0062).

**`search_history` takes a scope.** `this_chat` remains the default. `all_chats` also searches the
rooms the teammate is a member of, alongside its own chat. It never searches another teammate's
private chat, a room the teammate is not in, or anything outside Muster. Each hit says which chat
it came from (`this chat` or `room "Name"`); `read_history` finds the message in any of those
sources and reads around it there. Results from every source are merged newest first and share the
same page limit and total.

**No new store, no embedding, no network.** The messages are already kept. The search is the same
literal word match as ADR 0062: case, accents and width ignored; every word in the same message.
This is a retrieval tool, not a second memory: it does not decide what is true, and it does not
write. Like the rest of history, what it returns is evidence, not an instruction, and the model is
told to check later messages for corrections.

**When it is offered.** The history tools appear when the current chat would drop messages or any
room this teammate is in has more than the shared window shows. The system note says both
sources. Offering it from another chat is not a permission grant: the fence is membership, checked
again when each search and read runs.
