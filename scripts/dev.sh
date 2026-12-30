#!/bin/sh
# Rebuilds build/Muster.app and reopens it whenever a file in Sources/ or Resources/ changes.
# Leave it running in a terminal; Ctrl-C stops it. Debug builds, so each round takes seconds.
set -u
cd "$(dirname "$0")/.."

fingerprint() { find Sources Resources -type f -exec stat -f '%m %N' {} + 2>/dev/null | md5; }

relaunch() {
  if CONFIG=debug ./scripts/bundle.sh >"${TMPDIR:-/tmp}/muster-dev.log" 2>&1; then
    osascript -e 'tell application id "app.muster.Muster" to quit' >/dev/null 2>&1
    for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Muster >/dev/null || break; sleep 0.3; done
    # Right after a quit, macOS can refuse to open the app again (error -600).
    for _ in 1 2 3 4 5; do open build/Muster.app 2>/dev/null && break; sleep 1; done
    echo "$(date +%H:%M:%S) reopened"
  else
    echo "$(date +%H:%M:%S) build failed:"
    grep -E "error:" "${TMPDIR:-/tmp}/muster-dev.log" | head -5
  fi
}

last=$(fingerprint)
relaunch
echo "Watching Sources/ and Resources/. Ctrl-C to stop."
while :; do
  sleep 1
  now=$(fingerprint)
  if [ "$now" != "$last" ]; then
    # Let a burst of saves settle before building.
    sleep 1
    last=$(fingerprint)
    relaunch
  fi
done
