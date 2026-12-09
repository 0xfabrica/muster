# Every file change can be undone

Spec 0002, milestone 4. A wrong edit showed as a diff, and then the person had to fix it by hand or
dig in git; a teammate working outside a repository left no way back at all.

**The previous version is kept before the change.** Before `write_file` or `edit_file` changes a
file, `CheckpointStore` keeps it as it is: the path inside the workspace (resolved by the same rules
as the write, so nothing outside it is ever kept), the workspace's own folder, whether the file
existed, its bytes, and the card of the step. After the step it notes a fingerprint of what the step
left. A step that fails discards its checkpoint. A file over 25 MB is not kept; the step still runs,
with no Restore.

**Restore is the person's, not the teammate's.** The card of a write or an edit offers Restore while
its copy is kept. It puts the file back through the workspace's write rules, or removes a file the
step created. If the file changed after the step, the restore still wins (the person asked) and its
line says those later changes were replaced too. A checkpoint from a folder the teammate no longer
works in is refused. There is no model tool for it; the teammate reads, in its next answer, that
the person put the file back.

**Undo is undoable.** A restore first keeps the file as it is, under the line it leaves ("Restored
plan.md to before that step"), and that line offers Undo.

**It cleans up after itself.** Checkpoints live in Muster's support folder, one folder per teammate
with an index and a file each, never in `state.json` or the project. The newest 100 per teammate
are kept, and 200 MB in all; older ones go at launch and after each new one. A card whose copy is
gone says "Too old to restore" instead of offering a button that would fail. Deleting a teammate
deletes its checkpoints.

The cost is disk: a copy of each changed file, within those limits.
