# Reactions and replies are read by the teammate

The person can leave an emoji on a reply, or answer a particular message. Both are small, but
they only matter if the teammate notices them, so both go into what the model reads.

**A reaction becomes a note after the reply it is on**: `[The person reacted 👍 to this]`. It is
the person's, so only their reactions are written; a teammate's own reaction is not read back to
it. Reactions are one emoji each, checked in Core, so a reaction never carries words.

**A teammate may react too**, with the `react` tool, on the person's latest message. It is for
acknowledging without an answer. Nothing leaves the Mac, so it needs no approval.

**A reply keeps a quote, not just a link.** The quote is the message's text as it was, flattened to
plain words and clipped to 280 characters, so it survives a cleared conversation and reads the
same to any brain. The model sees `[Replying to this earlier message: "…"]` before the text.

**In a room, a reply passes the floor to the quoted author** when nobody is mentioned. A mention
still wins, and the room's turn limits (ADR 0005) are unchanged.

**Quiet activities fold.** Three or more in a row that only look or note something down become one
line with a sentence and a count. Anything that asks, edits, reaches out or failed stays a card,
so nothing that needs the person is ever folded away. Finished commands, page reads and connector calls
fold too; a new routine does not, since it is news. A connector call that failed and then worked before
the person wrote again folds with its retry, and the line says how many were retried.
