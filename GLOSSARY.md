# Muster

A Mac app where you run a small crew of AI teammates, each on the model that suits its job, who can hand work to each other.

## People and roles

**Crew**:
Everyone you have set up in Muster, taken together.
_Avoid_: Team, squad, workspace

**Teammate**:
One AI worker with a single job, its own instructions and its own brain. `Agent` in code.
_Avoid_: Bot, assistant, agent (in the interface)

**Lead**:
The teammate that takes broad requests, splits them up and hands the pieces to the others.
_Avoid_: Chief, manager, orchestrator, coordinator

**Role**:
The one-line job description shown under a teammate's name.
_Avoid_: Description, title

**Folder**:
A heading in the sidebar the person names, holding teammates and rooms. Each sits in one at most.
_Avoid_: Group, project, workspace

**Profile**:
The person's name and a few lines about them, which every teammate reads.
_Avoid_: Account, user settings

## Brains

**Brain**:
The model a teammate thinks with, plus the provider that serves it.
_Avoid_: LLM, engine, AI

**Provider**:
An endpoint that serves models in the chat completions format, with the user's own key or locally.
_Avoid_: Vendor, backend, API

**ChatGPT plan**:
A brain that uses the person's own ChatGPT plan. They sign in in the browser. It chats; tools stay on a key.
_Avoid_: Subscription, login, OAuth (in the interface)

## Work

**Handoff**:
One teammate passing a piece of work, with its context, to another.
_Avoid_: Delegation, transfer, routing

**Outcome**:
How a handoff ended, in the teammate's last line: done, unfinished, blocked, needs decision or
nothing to do. The card names it unless it is done.
_Avoid_: Status, result code, verdict

**Chain**:
Handoffs in a row, drawn as the path the work took. A teammate set to hold its work waits there
until the person passes its answer on or keeps it back.
_Avoid_: Pipeline, workflow, flow

**Plan**:
The short list of steps a teammate writes for a bigger job, shown as a card in its chat as it ticks
them off.
_Avoid_: Todo, checklist, task list, backlog

**Chat app**:
Telegram or Slack, where the person can message one teammate while Muster is open, through
their own bot or app and one paired chat. Approvals are never given there.
_Avoid_: Integration, channel, bridge

**Room**:
A conversation shared by several teammates and the user, where handoffs happen in the open.
_Avoid_: Group chat, channel, thread

**Host**:
The first member of a room, who answers when nobody is @mentioned.
_Avoid_: Owner, admin, moderator

**Mention**:
Writing `@Name` in a room to give that teammate the floor next.
_Avoid_: Tag, ping

**Job**:
A command a teammate started in the background, like a dev server or a long build. It keeps running
after the step that started it, until it ends, someone stops it, or the teammate is stopped.
_Avoid_: Task, process, background task

**Work**:
What a teammate has made in its chat (files it wrote, tables, charts, documents, voice notes),
listed in its panel by when. Read off the chat, not kept apart.
_Avoid_: Library (that is the place for connectors, skills and teammates), outputs, artifacts

**Timeline**:
One answer laid out in time: each brain call, tool, handoff and wait for the person as a bar, from
the teammate's start to its last word. Kept for the latest answers of the session.
_Avoid_: Trace, span (in the interface), profile

**Compact**:
To fold the older part of a conversation into a short summary so the teammate keeps working within
what its brain can read. The person's messages stay on screen; only what the teammate reads changes.
_Avoid_: Truncate, prune, summarize (as the action's name)

**Call**:
Talking with a teammate out loud: it listens until the person pauses, answers aloud, and listens
again. What is said lands in the chat as messages.
_Avoid_: Voice chat, conversation mode, phone call

**Checkpoint**:
The earlier version of a file Muster keeps before a teammate writes or edits it, so the person can
restore it from the card.
_Avoid_: Backup, snapshot, version (in the interface)

**Approval**:
The user's explicit yes before a teammate does anything that leaves the Mac.
_Avoid_: Confirmation, permission prompt

**Routine**:
A job a teammate repeats on a schedule without being asked again; runs while the app is open.
_Avoid_: Automation, workflow, cron, job

**Connector**:
One Model Context Protocol server the person adds for the crew, and switches on per teammate: a
command on the Mac or an https address.
_Avoid_: Plugin, integration, app, extension

**Connect** (a connector):
Signing in to a hosted service through the browser so a connector can use it; Disconnect forgets it.
_Avoid_: Authorize, link, log in (in the interface)

**Tool**:
One thing a teammate can do through a connector, named `<connector>__<tool>`; the interface shows
it as an Activity card.
_Avoid_: Function, action, API call

**Reference**:
Something picked with @ or / in the message field: a teammate, a file, a skill, or a connector lent
for one message.
_Avoid_: Tag, attachment (for skills and connectors), slash command

**Choice**:
A question a teammate asks with options; the person answers by picking, by writing their own under
Other…, or by replying in the message field. Once answered it folds to one line that opens again on
a click. Asked again with the same id, the older card folds to Replaced.
_Avoid_: Poll, form, quiz

**Ship request**:
A card asking the person to approve merging one pull request: Approve or Deny, or a typed "ship it".
It follows the pull request on GitHub and folds to Shipped once it lands. Approve is not the merge;
the teammate still merges, after checking the commit is the one asked about.
_Avoid_: Merge button, deploy, release

**Quick Ask**:
A small message field that opens over any app with a shortcut (⌥Space unless changed in Settings),
for sending a teammate a line without bringing the window forward.
_Avoid_: Spotlight, launcher, quick add

**Draft**:
An email or message a teammate wrote for the person, shown as a card they edit and send themselves.
_Avoid_: Outbox, pending send

**Panel**:
The column beside a teammate's chat with its routines, connectors, skills, files and memory.
_Avoid_: Inspector, details, sidebar (that is the crew list)

**Skill**:
A folder of instructions (a SKILL.md and the files it points to) that a teammate loads when a
task calls for it. Installed once for the crew, switched on per teammate.
_Avoid_: Plugin, prompt, recipe

**Teammate file**:
A teammate exported to share: instructions, skills, routines and the connectors it expects, with
nothing private. Importing it adds the teammate with its routines paused.
_Avoid_: Bundle, package, template (that is the Library's)

**Library**:
Where the person adds connectors, skills and ready-made teammates.
_Avoid_: Marketplace, store, catalog (in the interface)

**Template**:
A ready-made teammate in the library: a job, instructions, a character and the connectors it uses.
_Avoid_: Preset, bot

**Recall**:
What a teammate brings from its other conversations: its private chat when it speaks in a room,
and its rooms when it speaks in private. Never another teammate's chats.
_Avoid_: History sharing, context leak

**Workspace**:
The folder a teammate works in: its own, or a project the person gave it. The only place its commands can write, unless the teammate is in full access.
_Avoid_: Computer, sandbox, box

**Cloud computer**:
A remote computer assigned to one teammate, with its own files and processes, separate from that teammate's Workspace on the Mac.
_Avoid_: Remote workspace (for the computer itself), shared VM

**Ask first**:
The default permission: every command and every page waits for the person's Run or Deny.
_Avoid_: Manual, confirm, locked

**Auto**:
The permission that reads web pages on its own; commands still wait.
_Avoid_: Trusted, hands off

**Full access**:
The permission that asks nothing for commands or web pages and runs commands without the sandbox: the teammate uses the Mac with the person's own permissions, inside or outside its workspace. Chosen per teammate.
_Avoid_: Admin, root, unrestricted

**Project**:
A folder of the person's (usually code) that a teammate works in instead of its own folder.
_Avoid_: Repo (for the folder), upload, mount

**Google app**:
Gmail, Calendar, Drive, Docs or Sheets, switched on in Settings after the person signs in with a
desktop client they created. A teammate reads it freely. A draft, an event or a sheet row asks first.
_Avoid_: Connector (that is an MCP server), integration

**Mac app**:
Calendar, Reminders or Contacts on this Mac, each switched on in Settings. A teammate reads it
freely and adds an event or a reminder only after an approval.
_Avoid_: Connector (that is an MCP server), integration, permission (in the interface)

**Other apps**:
Computer use as the person sees it: a teammate reads what an open app shows after an Allow, and
clicks, types or presses keys there one step at a time, each after a Run. Switched on in
Settings ▸ Mac apps.
_Avoid_: Screen control, automation, desktop agent

**Vault**:
Logins the person saved: the site and username in Muster, the password in the Keychain. A
teammate fills one after a Run, only on its own site, and never reads the password.
_Avoid_: Password manager, credentials, secrets (in the interface)

**Imported character**:
A shape the person brings in for a teammate, in the open avatar format: one outline and where
the eyes go. Muster draws it like its own characters.
_Avoid_: Custom avatar, skin, sprite

**Memory**:
A short fact kept across conversations: owned by one teammate, scoped to one room, or shared with the whole crew. Memories survive clearing a conversation.
_Avoid_: Knowledge, notes, context

**Activity**:
One thing a teammate did or asks to do with a tool, shown as a card in its chat.
_Avoid_: Action, step, tool call (in the interface)

**Fold**:
Three or more quiet activities in a row (reading, looking in folders, checking git) drawn as one
line that says what was done and how many. It opens to show each one.
_Avoid_: Steps, log, trace

**Reaction**:
One emoji left on a message. The person reacts to a teammate's reply and the teammate reads it
as a note; a teammate reacts to the person's message instead of answering when a word is too much.
_Avoid_: Like, emoji reply

**Reply**:
A message that answers an earlier one. It carries a quote of it, shown above the bubble and read
by the teammate. In a room, a reply goes to whoever wrote the quoted message unless someone else
is mentioned.
_Avoid_: Thread, quote reply

**Data card**:
Rows, a chart, or a saved write-up that a teammate shows in the chat. A row can offer one button:
it asks for a draft, or it records a yes.
_Avoid_: Widget, dashboard, table (in the interface)

**Voice note**:
A short reply the person can hear. The words stay in the chat. Spoken by the Mac, or by OpenAI
when the person picks that voice.
_Avoid_: Audio message, TTS, podcast
