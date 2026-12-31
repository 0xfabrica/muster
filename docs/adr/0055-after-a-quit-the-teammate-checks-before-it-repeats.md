# After a quit, the teammate checks before it repeats

Idea taken from a published research prototype of a proactive coding agent (MIT;
github.com/deepseek-ai/dsh-superagent-prototype): work restarted after the host went down begins
with a note to check the directory, the history and the outside world before repeating any action.
Restated for Muster; nothing of its code is used.

Quitting Muster mid-answer marks every running or waiting step "Interrupted when Muster quit." The
teammate read that card as a failure, and a failure is something a model tries again. A command
that was running may have finished: a deploy, a payment page, a commit. Doing it again blindly can
send, write or charge twice.

**Only running steps count.** At launch, each step that was running when Muster quit is noted on
its conversation (`Conversation.cutOff`, its kind and subject). A step still waiting for the
person's yes never ran, so it is not noted.

**Told once.** The next answer of that teammate carries one harness line naming the cut-off steps:
they may have finished or half finished; before doing them again, or anything after them that
changes files, runs a command or leaves the Mac, check where things stand with the tools, and tell
the person when that cannot be known. The note is cleared as soon as it is given, so later answers
and later launches start clean.

The harness does not try to find out itself whether the step finished. It cannot know what a
command did, and the teammate has the tools to look (`read_git`, `read_file`, a job's output).

**A server asks first (2026-12-30).** Its workspace remembers each step, so after a restart the server finds out how it ended and tells the
teammate. When nobody can say, the work does not go on by itself (ADR 0078).
