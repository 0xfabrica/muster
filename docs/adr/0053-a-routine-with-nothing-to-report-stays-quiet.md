# A routine with nothing to report stays quiet

Idea taken from a published research prototype of a proactive coding agent (MIT;
github.com/deepseek-ai/dsh-superagent-prototype): work that ends with nothing for a person to see
or do closes without a message. Restated for Muster's routines (ADR 0008); nothing of its code is
used.

An hourly inbox sweep that finds nothing used to post its instructions and a "nothing new" reply
in the chat and send a notification, twelve times a day. Check-ins already had a way out: answer
with the single word `QUIET` and the beat leaves no trace.

**Repeating routines get the same way out.** Each run of a repeating routine carries a harness note:
if it finds nothing the person needs to see or act on, answer `QUIET`. The run's messages, steps
included, are removed, no notification is sent and nothing is read aloud. A routine that asks for
a report, a summary or a reminder always gives it; the model is told so.

**Only the word counts.** An empty answer is a failed run, and its error stays in the chat; a
stopped run is not quiet either. One-off wake-ups (`come_back_later`) keep their rule of saying in
one line that nothing changed: the person or the teammate set them for one moment, and silence
there would read as forgotten.

**The person can still tell it ran.** The routine row says "Last run quiet" until a run says
something. That is the only trace, and it is enough to tell a quiet routine from a broken one.
