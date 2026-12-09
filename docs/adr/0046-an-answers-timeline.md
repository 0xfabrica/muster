# An answer's timeline, kept in memory

"Why did that take so long" had no answer short of reading the conversation and guessing. Usage
says where the tokens go over days; nothing said where the seconds of one answer went.

**What is recorded.** From the moment a teammate starts answering to its last word, each step is
a span with its start and end: every call to a brain (with when its first word, thought or tool
call arrived, and what the provider counted), every tool, every handoff, and the time an approval
card waited for the person. A teammate handed work writes its steps into its asker's timeline, one
level deeper, so a handoff's bar holds its teammate's own bars. A failed brain call that is tried
again or passed to the backup is its own bar, marked failed.

**What is shown.** A reply's actions gain a chart button that opens a sheet: the answer's total,
time in brains and in tools, time waiting for the person if any, and tokens; then one row per step
on a shared time axis. A brain's bar is fainter until its first word, which separates a slow model
from a long answer. The slowest brain call or tool is marked in amber; a handoff is never the
slowest (it holds other steps), and a tool's time waiting for an OK is taken out of its own.
While an answer runs, the sheet grows with it.

**Kept in memory only.** The latest 40 answers, since Muster opened. A timeline holds tool
arguments' subjects (a file name, a command's first line), so it never goes to `state.json` or
logs; an older reply simply has no chart button. If the need turns out to span sessions, saving
durations without subjects is the next step, not saving these.
