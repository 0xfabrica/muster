# Calendar, Reminders and Contacts go through Apple's frameworks

A teammate can read the person's calendar, reminders and contacts, and can add an event or a
reminder. Each app is a switch in Settings, off until the person turns it on, and that turn asks
macOS with its own prompt. After that, reading needs no card. Adding does: the chat shows what
would be added, and nothing is written until Allow.

**Why not a connector, and not computer use.** These three have public frameworks (EventKit and
Contacts), so the app asks for them by name and macOS can show a real permission. An MCP server
would be a second program holding the same access, and driving the apps through the accessibility
tree (later on the roadmap) would be broader than this job and harder to explain in a card.
Messages and Home stay out until there is a reason to add them.

**Why reads do not ask again.** The switch is the permission. A card on every "what's on Thursday"
would train the person to click Allow without reading it, which is the card we want them to read
when something is about to be added.
