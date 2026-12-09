# Who a room message is addressed to

A room today answers the person only when they type an `@`, or when they reply to a message. A
message that says "Dani, ¿qué opinas?" out loud is answered by the host, which is the wrong
teammate and looks like the room ignoring it. This spec fixes the case where the person addressed
someone without the `@`, and adds one place where a typed classifier (TypeSafe's Jev) may fill the
gap when nothing else does.

**For the implementing agent:** read `AGENTS.md`, then `docs/adr/0005` (the floor by mention) and
`docs/adr/0002` (provider protocol and keys). Stage 1 is shippable on its own and needs nothing external.
Stage 2 is written but blocked on TypeSafe's public API: do not invent an endpoint, an auth header
or a request shape. Keep the clean-room rule: the TypeSafe skill (`typesafe-ai/skills`, MIT) may be
read for the API's shape, never copied into `Sources/`.

## Problem Statement

`AppModel.post(_:to:references:replyingTo:)` decides who answers in three steps, and only three:

```swift
var queue = Self.mentions(in: text, among: members)                  // @Name only
if queue.isEmpty, let author = answered?.author { queue = [author] } // the reply target
if queue.isEmpty, let host = room.hostID { queue = [host] }          // the host
```

So, in a room of four, "Dani, ¿qué opinas de esto?" is answered by whoever joined first. From the
person's side the room did not listen. From the teammates' side nobody knows they were asked. And
nothing in the thread records who was supposed to answer, so the mistake cannot be seen or fixed
without posting again.

The same happens with a name in a reply: replying to a teammate's message and naming a different
one inside the text still goes to the reply's author.

## Solution

Two stages, each useful without the other.

**Stage 1, deterministic.** A name the person wrote as a vocative counts as addressing that
teammate, with or without `@`: at the start of the message, or of a sentence, followed by `,` or
`:`. "Dani, ¿qué opinas?" and "Dani: mira esto" address Dani; "Bills are due" does not, because a
name followed by an ordinary word is a word, not a name. The person's own mention rules stay ahead
of it, and the reply still works as it does today.

**Stage 2, a typed question.** When the message names nobody and answers nobody, one typed question
decides who it is for: a Choice over the room's members plus "nobody", with the members' names and
roles, the last few lines of the thread and the reply target as its state. It answers who, never
whether, in which order, or what they say. A timeout and a failure both fall back to the host, so a
classifier that is down never leaves a room mute.

Whatever the answer, the decision is written on the message and shown under it ("Asking @Dani"), so
the person can see and correct it. That is the difference between this and the hidden orchestrator
ADR 0005 rejected: the routing stays readable in the thread.

## User Stories

1. As a person, I want "Dani, ¿qué opinas?" to reach Dani without typing an `@`, so that naming someone in a room is enough.
2. As a person, I want a message that names nobody to still reach somebody, so that the room never goes quiet because of a missing `@`.
3. As a person, I want to see who my message was given to, so that a wrong guess is visible before the answer arrives.
4. As a person, I want to correct it by naming someone, so that my words beat any guess.
5. As a teammate, I want to be told the message was for me and what it said, so that I can answer rather than guess why I have the floor.
6. As the owner of a Mac without network or without a TypeSafe key, I want rooms to work exactly as they do today, so that the classifier is an improvement and never a dependency.

## Decisions

**The precedence is @, then reply, then the classifier, then the host.** (Since ADR 0005's
2026-12-09 update, the teammate who last answered comes before the host; a classifier, when built,
slots in before that.) ADR 0005 says a reply goes
to the message's author "unless someone else is named", and an explicit `@` is the person naming
someone on purpose. (If the product ever wants the reply above an explicit mention, it is one swap
in `post()`; it is not part of this spec.)

**Only the person's messages are classified.** `post_in_room` from a teammate keeps `@` mentions
only: a teammate's turn should not spend a third-party call, and its `@` is visible in the room.

**The classifier decides recipients only.** Not the order, not the turn budget (`maxRoomTurns`,
`maxTurnsPerTeammate`), not whether a teammate may hand off. `runRoom` is unchanged: it takes the
queue it is given and follows `@` mentions from there.

**It never blocks a room for long.** 2.5 s timeout, cancelled with the room run, and any failure is
the host. A room shows its typing dots from the moment the person posts; the classifier runs before
the first turn, so the cost is one call with no tokens on screen.

**It is off until the person turns it on.** A flag in Settings, off by default, next to the other
keys, and rooms behave as today with it off. Nothing is sent anywhere unless the person has added a
TypeSafe key.

**No new chat surface.** The decision lives on `ChatMessage` (`addressedTo`, `addressedBy`), not in
a separate log, so it survives a reload and a room export shows it.

## Stage 1: the deterministic name

- Add `AppModel.directedMentions(in:among:)`, next to `mentions(in:among:)`, sharing the same
  escaping and word-boundary care. A member's name matches when it sits at the start of the text or
  after `. `, `? `, `! ` or a newline, and is followed by `,` or `:`. Case-insensitive, the `@` is
  optional, and a name that is also a common word needs the comma like any other.
- `post()` asks `mentions` first, then `directedMentions` for names that were not `@`ed, then the
  reply, then the host. The queue keeps first-appearance order, as today.
- A teammate's own turn is not affected: `runRoom` still only follows `@`, because a model writing
  "Dani, thanks" to a colleague should not reopen the room.
- `RoomTests` covers: "Dani, ¿qué opinas?" → Dani; "Dani: mira esto" → Dani; "Bills are due" → no
  one; "no one" → no one; "@sales outbound then @Fleet" unchanged; a reply to Ana whose text says
  "Dani, ..." → Dani, and Ana stays reachable when nobody is named.

**Done when:** `swift build` has no warnings, `./scripts/test.sh` passes with the new cases, and a
snapshot of a room with the answer in it shows nothing moved in the thread.

## Stage 2: one typed question, behind a flag

- `public protocol RoomTargeting: Sendable { func addressed(_ text: String, in room: Room, members: [Agent], replyingTo: Agent?, recent: [ChatMessage]) async -> [UUID]? }`
  in `Sources/MusterCore`. Nil means "no opinion" and is the same as a failure: the host answers.
- `JevTargeting` conforms, reading its key from the Keychain like every other provider (never
  `state.json`), and to be written against TypeSafe's published API only. Its question is one Choice
  with an option per member name plus "nobody", and its state is the names and roles, the last three
  room lines with their speakers, and the reply target if any. No score thresholds: a Choice, or
  nothing.
- `AppModel` holds an optional `roomTargeting` seam, set at launch from the flag and the key, so
  tests use a stub and never touch the network. `AppModel.offline` leaves it nil.
- The call site is one place: after `directedMentions` comes back empty and the reply yielded
  nothing, before the host fallback. Its answer is filtered to room members and capped at the three
  that `maxTurnsPerTeammate` allows to be useful.
- `ChatMessage` gains `addressedTo: [UUID]?` and `addressedBy` (a small enum: mention, name, reply,
  model, host). The room view shows "Asking @Dani" as a quiet line under the person's message,
  reserving its space from the start so nothing shifts when it appears.
- Settings gains the flag and a "TypeSafe key" row in the same place as the other provider keys.

**Blocked on:** TypeSafe's public endpoint, auth and JSON. Until then `JevTargeting` is a `// TODO`
behind the protocol and the flag is not shown. A private SDK or an undocumented endpoint does not
go in: it is the same rule as ADR 0006's fence and the provider rule in `AGENTS.md`.

**Done when:** with the flag off, the suite is green and a room makes exactly the calls it makes
today; with the flag on and a stubbed targeting that answers "Dani", a message naming nobody reaches
Dani; with the stub throwing, it reaches the host; with the stub hanging, the room answers in under
three seconds. Tested quietly: no test reaches the Mac off.

## Out of scope

- An orchestrator deciding turns, order, tools or content. That is the thing ADR 0005 rejected.
- Classifying a teammate's own messages, or the room's hand-offs.
- Any change to `maxRoomTurns`, `maxTurnsPerTeammate` or `ask_teammate`.
- Editing a message to re-route it: the person corrects by writing again with a name.

## Definition of done, whole

`swift build` without warnings, `./scripts/test.sh` green, `./scripts/test-offline.sh` green, room
snapshots looked at in light and dark with the targeting line shown and absent, a new ADR written
that amends ADR 0005 (what was added, and that the `@` still wins), and `GLOSSARY.md` carrying the
word for the line if it needs one.
