# A teammate keeps a scratchpad

A **Plan** (ADR 0033) is one job's short list, drawn as a card in one conversation. **Memory**
(ADR 0007) is what the team knows about the person, shared through every prompt. Neither is the
right place for a working note that has to survive clearing or compacting one chat: the thread of
a long job, a reference, a checklist item that belongs to this teammate alone.

**Each teammate has a scratchpad.** `Agent.scratchpad` is an ordered list of small items: a short
id, text, whether it is done, and when it was made and changed. It lives in `state.json`, next to
the teammate, so it outlives a conversation window, a Clear, a Compact and an import/export of the
crew. It is not a secret store: passwords, keys and card numbers stay in the Keychain and the
instructions already say so. The list holds at most 50 items of at most 500 characters; a list
answer stops at 12,000 characters and says there is more.

**The model works it with four tools.** `scratchpad_list`, `scratchpad_add`, `scratchpad_update`
(change the text, mark done or reopen) and `scratchpad_remove`, by the short eight-character id
shown in a list. They are deferred tools (ADR 0040), so they cost nothing in the usual prompt until
the model searches for them. A non-empty scratchpad is put in front of its teammate at the start
of every answer, last 20 items at most, so it does not need to remember to open it first. Unlike
Plan, it is not a card: the person reads it in the conversation's tool result or asks for it.

**What it is not.** It does not grant anything. Writing an item changes no fence and asks for no
approval; it is the teammate's own note, like a file in its workspace but smaller and always in
view. It is not the person's profile, and no other teammate reads it.
