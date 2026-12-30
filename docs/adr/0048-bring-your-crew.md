# Bring your crew: one preview for every way teammates arrive

Teammates could come one file at a time. People also keep agents elsewhere, as Markdown files
with a name and a description at the top (coding tools keep them in a project's `.claude/agents`
or `agents` folder), and want to move a whole crew between Macs.

**One way in.** Import Teammates… (in the File menu, the sidebar's +, and at the end of the
Library's teammates) takes a crew file, a teammate file, one Markdown agent
or a folder of them. It opens a sheet that names those formats, shows a Markdown agent, and takes
a drop or a choice, so nobody meets a file panel without knowing what it wants. A folder is searched where those tools keep agents, not deeper. Whatever it
is becomes the same preview: each teammate with a box to tick, the name it takes here (a number
after it when the crew already has one), what comes with it and the connectors this Mac lacks.
Nothing changes until Add.

**What a Markdown agent gives.** Its name (written for people: `code-reviewer` → Code Reviewer),
the first sentence of its description as the role, and the text under the block as instructions.
Other keys, like a model or a tool list, are left: they name another product's models and tools,
and here the brain is whatever this Mac has keys for and the tools are Muster's own, fenced as
always (ADR 0006). Colors and shapes vary across the crew.

**A crew file.** Export Crew… (the File menu and the sidebar's +) writes every teammate as its teammate file has it (ADR 0027:
no keys, memories or conversations) and the rooms they share by position. On import a room comes
along only when every member does, in its speaking order. Routines arrive paused, as before.
