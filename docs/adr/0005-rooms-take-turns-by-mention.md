# Rooms pass the floor by @mention, not through an orchestrator

In a room, whoever the person @mentions speaks, in order; with no mention, the host (first member)
does. After each turn, any members the speaker @mentioned are queued next. The room goes quiet when
nobody is mentioned. A message from the person allows at most eight turns, and three per teammate.

We chose plain-text mentions over a hidden orchestrator model or a tool call for two reasons. They
work the same on every brain, so a mixed room needs nothing beyond chat completions. And the person
can see and steer every hand-off: it is written in the thread, in bold.

Each teammate reads the room with its own lines as `assistant` and everyone else's as named `user`
lines, merged so roles alternate, which some providers require. Rooms do not get `ask_teammate`:
anyone needed should be in the room, where the exchange is visible.

**Update (2026-12-09, who gets an unaddressed message).** The order is now: the people the
message @mentions; the whole room, in parallel, when it addresses everyone ("everyone", "entre
todos") or pastes a GitHub pull request link and names nobody; the author of the message it replies
to; the teammate who last answered in the room; and only then the host. Answering the host after a
conversation had moved to someone else read as the room changing the subject: a follow-up with no
name nearly always continues with whoever just spoke. A name still wins over that guess, and the
turn limits above are unchanged. `AppModel.roomAddressedIDs(for:in:priorMessages:)` is the one place
that decides; `RoomTests` covers the follow-up case.
