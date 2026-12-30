#!/bin/sh
# The offline suite in three processes at once, after one build that fails on warnings.
# Most tests run on the main actor, so inside one process they wait for each other however many
# cores there are. The last group is everything the first two leave out: a new suite always runs.
set -eu
cd "$(dirname "$0")/.."

swift build --build-tests -Xswiftc -warnings-as-errors
expected=$(swift test list --skip-build 2>/dev/null | grep -c .)

logs=$(mktemp -d -t muster-shards)
trap 'rm -rf "$logs"' EXIT
first='Tests\.[A-L]'
second='Tests\.M'
# Nothing writes to the build folder from here on, so the processes can share it.
shard() { name=$1; shift; ./scripts/test-offline.sh --skip-build --ignore-lock "$@" >"$logs/$name" 2>&1; }
shard 1 --filter "$first" & one=$!
shard 2 --filter "$second" & two=$!
shard 3 --skip "$first" --skip "$second" & three=$!
status=0
wait $one || status=1
wait $two || status=1
wait $three || status=1

cat "$logs"/*
ran=$(sed -nE 's/.*Test run with ([0-9]+) tests? .*/\1/p' "$logs"/* | awk '{ total += $1 } END { print total + 0 }')
echo "test-shards: $ran of $expected tests ran."
if [ "$ran" -ne "$expected" ]; then
  echo "test-shards: a test ran twice or not at all." >&2
  exit 1
fi
exit "$status"
