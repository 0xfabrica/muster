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

**Update (2026-12-22, the rest, and several people).** "El resto, ¿cómo lo veis?" woke the one
teammate who had just answered, and nobody else. `RoomAddress` now also reads: "the rest" (whoever
has not answered the previous message), "everyone but …", a name called without an @ at the start or
end of the message, and words said to several people ("guys", "¿qué opináis?"), which go to the whole
room in parallel. It is a set of phrases in Spanish and English, not a model call: it is instant,
free and testable, and when no phrase fits, the order above still decides. A phrase must address
people: "arregla el resto" and "the rest of the files" stay with whoever was speaking.

A teammate that only saves a memory or takes work on, without a word, is asked once for its answer.
Before, that turn left nothing in the room.

**Update (2026-12-23, rounds, and a bare "?").** Everyone who is due speaks at once: the people a
message @mentions, and the teammates a turn names, no longer wait in line for each other. They read
the same view of the room, and whoever they name makes up the next round, inside the same limits of
eight turns and three per teammate. The price is that two teammates named together do not see each
other's answer until the round after; people in a room do not either. A teammate named by another is
told who named it and answers that, not the person's message again. A post that names someone while
the room is talking brings them into the next round; before, that turn was lost.

"?" or "hola?" carries no request. It goes to whoever still owes an answer to the last real message,
which they are shown again; before, it went to the last speaker, who had nothing to answer. A turn
that ends with no words at all is asked for once more before the room shows an error.
