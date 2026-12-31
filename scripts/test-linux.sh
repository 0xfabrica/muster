#!/bin/sh
# The engine and Muster Server on Linux: built with warnings as errors, then every test that does not need a Mac.
# Those are named in Package.swift (whole files) or marked `.needsAMac`, and the run says how many it skipped.
set -eu
cd "$(dirname "$0")/.."
[ "$(uname)" = Linux ] || { echo "This is for Linux. On a Mac: ./scripts/test-shards.sh" >&2; exit 2; }

swift build --build-tests -Xswiftc -warnings-as-errors
expected=$(swift test list --skip-build 2>/dev/null | grep -c .)
log=$(mktemp)
trap 'rm -f "$log"' EXIT
status=0
swift test --skip-build >"$log" 2>&1 || status=1
cat "$log"
ran=$(sed -nE 's/.*Test run with ([0-9]+) tests? .*/\1/p' "$log" | awk '{ total += $1 } END { print total + 0 }')
echo "test-linux: $ran of $expected tests ran, $(grep -cE 'Test .* skipped' "$log" || true) of them skipped."
[ "$ran" -eq "$expected" ] || { echo "test-linux: a test ran twice or not at all." >&2; exit 1; }
exit "$status"
