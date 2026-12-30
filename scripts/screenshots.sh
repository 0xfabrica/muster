#!/bin/sh
# Renders the README's pictures into docs/screenshots with the demo crew. Run it when the main
# window changes, then look at each one before committing.
set -eu
cd "$(dirname "$0")/.."

swift build --product MusterSnapshot
snap=.build/debug/MusterSnapshot
out=docs/screenshots

# Agents by index in the demo: 2 is Fleet (code), 5 is Inbox (email).
"$snap" "$out/code.png" --agent 2 --dark
"$snap" "$out/commit.png" --agent 2 --commit --dark
"$snap" "$out/jobs.png" --agent 2 --jobs --dark
"$snap" "$out/email.png" --agent 5 --mail --sent-draft --dark
"$snap" "$out/room.png" --room
"$snap" "$out/connectors.png" --library connectors --dark
"$snap" "$out/timeline.png" --timeline --dark
"$snap" "$out/panel-light.png" --panel
"$snap" "$out/panel-dark.png" --panel --dark
