# Skills, the library and teammate templates

**Skills are Agent Skills folders.** A skill is a folder with a SKILL.md (front matter with `name`
and `description`, instructions below) and any files it refers to: the open layout other agents
already use, so a skill written for them works here unchanged. Muster copies installed skills into
`Skills/` next to the state file and leaves symbolic links behind, so a skill can never point a
teammate at files outside its folder. Skills are switched on per teammate, like connectors.

**Loaded on demand.** A teammate's prompt lists only each skill's name and description. The
`use_skill` tool returns the instructions and the list of files; `read_skill_file` reads one of them,
inside the folder only. Nothing in a skill runs: scripts in a skill are text to read, and a teammate
that wants to run one still goes through `run_command` and its approval card (ADR 0006), unless the
teammate is in full access.

**One library, beside the crew.** Connectors, skills and ready-made teammates live in one sheet
opened from the foot of the sidebar (and ⇧⌘K). It sits over the chats rather than replacing them, so
the main window stays the crew's. Skills found in `~/.claude/skills`, `~/.agents/skills` and
`~/.codex/skills` are offered for import; nothing is copied until the person adds one.

**Templates are data.** `TeammateCatalog.templates` holds a handful of teammates we wrote: a job,
instructions, a character and the connectors that job uses. Adding one is the same as building it
by hand, with the connectors the crew already has switched on.

**A shared catalog later, not now.** A public catalog where people publish teammates and skills is
best served from outside the app: a static JSON index (and the folders it points to) in a GitHub
repository, which a website can render and the library can read. That needs no backend, works for a
private fork, and keeps the app useful offline. The in-app shape is already the one it would fill.

**Connector marks.** Tiles show each service's real mark, from SVGL (MIT) and Simple Icons (CC0),
embedded as SVG and drawn by `NSImage`; nothing is fetched at runtime. `docs/brands.md` lists the
sources. Marks identify the service only; brands Simple Icons removed at the owner's request are
taken from SVGL or fall back to an SF Symbol.
