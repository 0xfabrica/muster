# A teammate can work in a project folder

A teammate can be pointed at a folder of the person's, usually a code project, from its ⋯ menu or its
editor. That folder then is its workspace: `list_files`, `read_file`, `write_file`, the new
`edit_file` and `search_files`, and `run_command` all work there instead of in
`Workspaces/<id>`. The path is stored on the teammate; nothing is copied, and pointing it back at its
own folder leaves the project as it was.

**Same fences as ADR 0006, moved.** Paths still resolve through symlinks and anything outside the
project is rejected; commands still run under the sandbox profile, now writable only at the project
and temporary folders, and still wait for Run — unless the teammate is in full access (ADR 0006).
File edits inside the project need no approval: the person chose the folder for this teammate, and a
project under git shows every change in its diff.

**Edits are exact replacements.** `edit_file` replaces one exact piece of text, and fails when that
text is missing or appears more than once unless `replace_all` is set. Rewriting whole files with
`write_file` loses work when a model's copy is stale; an exact match either lands where it was meant
or tells the model to read again. `search_files` skips hidden and generated folders
(`node_modules`, `build`, `DerivedData`…) so answers stay about code people wrote. Commands may ask
for up to 600 seconds, for builds and test runs.

**Why not upload.** Copying a project in would split it in two, and the person's editor, git and
tools would not see what the teammate did. Working in place keeps one copy.

**Nothing inside `.git`.** File tools refuse any path with a `.git` component. A hook in
`.git/hooks` or a `core.fsmonitor` line in `.git/config` would run the next time the person uses
git, in their own terminal, outside every fence. Reading there stays allowed.

**Git, read-only.** In a repository the teammate gets `read_git` (status, diff against the last
commit, last 20 commits), with no approval since it only reads. The panel shows the branch and the
changed files. Muster runs git itself with an argument list (no shell), under the command sandbox (or
the outer one, see ADR 0006), without one when `sandbox-exec` is gone (read-only git needs no fence),
with `core.fsmonitor=false`, `core.hooksPath=/dev/null`, `--no-ext-diff` and `--no-textconv`, so
nothing a repository carries in its config runs when Muster looks at it. Committing, branching and pushing stay with the person, or with `run_command` and its Run
card (unless the teammate is in full access).

**Edits show their diff.** The card keeps the whole changed lines, removed then added, with lines
the edit left alone set aside; the model only reads where the edit landed.

