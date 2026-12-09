# Rare tools load when they are needed

Spec 0002, milestone 3. Every request carried every tool's full schema, so a teammate with Mac
apps, computer use and the vault on paid for them on every step, and the model read through tools
it would not touch.

**Common tools stay; rare ones wait by name.** Files, commands and jobs, the plan, saved output,
git, the web, memory, routines, drafts, skills, choices and reactions, rooms and handoffs, Google
and connectors (already offered compactly) are sent as before. Mac apps, computer use, the vault,
data cards and voice notes are deferred: the instructions list each one's name and first sentence,
and `tool_search` hands back the full schema. The split is code, not a setting.

**Loading is per conversation.** `tool_search` takes `select:name,name` for exact names or words
matched against names and summaries, returns at most six schemas and names what matched nothing.
What it loaded is kept on the conversation (`loadedTools`, empty in older state) and sent whole
from the next step on, exactly as it would be undeferred; clearing the conversation clears it.
The list of tools still to load shrinks as they load.

**An unloaded call runs nothing.** A call to a deferred tool that is not loaded is answered with
"`name` is deferred. Call tool_search with select:name first." No card, no approval, no effect.
Loading never widens the fence: a loaded tool asks exactly as it always did.

**What it saves.** Measured on a project teammate's tool block (`PromptMakeup.tools`): with
computer use on, 3,803 tokens become 2,435 (36% less). With it off, the deferred groups are only
data cards and voice notes, and 2,705 become 2,435 (10%). The saving grows with what a teammate has
switched on; a teammate pays for a rare tool only in a conversation that uses it, plus one step to
load it.

Suites that test the rare tools themselves offer every tool whole (`offersEveryTool`), as before
this change; the deferral has its own tests.
