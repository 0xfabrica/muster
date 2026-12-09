#!/bin/sh
# The tests, with no way off this Mac: any connection to an address other than this Mac's, or any
# start of a connector runtime (npx, node, uvx, docker…), kills the run on the spot. A model built
# with `AppModel.offline` already fails a test that reaches out; this catches whatever does not
# go through it. Takes the same arguments as scripts/test.sh.
set -eu
cd "$(dirname "$0")/.."

profile='(version 1)
(allow default)
(deny network-outbound (with send-signal SIGKILL))
(allow network-outbound (remote ip "localhost:*"))
(allow network-outbound (remote unix-socket))
(deny process-exec (with send-signal SIGKILL) (regex #"/(npx|node|uvx|uv|docker|bunx|deno)$"))'

log=$(mktemp -t muster-offline)
trap 'rm -f "$log"' EXIT
# SwiftPM's own sandbox cannot start inside this one; the tests fence their commands either way.
status=0
sandbox-exec -p "$profile" ./scripts/test.sh --disable-sandbox "$@" >"$log" 2>&1 || status=$?
cat "$log"
if ! grep -q "Test run with" "$log"; then
  echo "test-offline: the run was killed: a test tried to leave this Mac." >&2
  echo "Run again with --no-parallel; the last test that started is the one (or one before it left a task running)." >&2
  exit 1
fi
exit "$status"
