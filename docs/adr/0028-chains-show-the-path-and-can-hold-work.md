# Chains show the path, and a teammate can hold its work

Work already passes from teammate to teammate through `ask_teammate` (ADR 0004). A chain is not
a new mechanism: it is how a run of those handoffs is drawn, plus one switch on the teammate.

**Two or more handoffs in a row are drawn as one chain**: a line with each teammate's face and name
in the order they were asked ("Rentals → Fleet → Markets"), and how many have answered. Their
cards sit under it. The chain stays open while any answer is missing or waiting for the person,
and folds once every answer is in; the person can open or close it at any time.

**"Wait for my OK before its work is passed on"** is a switch in the teammate's editor. When a
teammate with it on answers a handoff, the answer shows on the card with Keep it or Pass it on,
and the teammate that asked waits there, the same way it waits for an approval. Pass it on gives
it the answer. Keep it tells it the person kept the answer back and to stop; the answer is never
read back to it, now or in later turns.

**The person decides, not the model.** The switch belongs to the teammate that holds, not to a
tool argument, so a lead cannot skip the review by asking differently. Several held answers can
wait at once; the asker waits until each one is settled.

After a restart nobody is waiting any more, so an answer still on hold is marked kept back.
