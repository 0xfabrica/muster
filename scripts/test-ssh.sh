#!/bin/sh
# The SSH transport against a real server: macOS's own sshd, as this user, on a free port of this
# Mac, with throwaway keys. Apart from the offline suite because it starts a server, which macOS does
# not allow inside that suite's sandbox.
# With MUSTER_LAB=<lab.json>, also against the Linux lab of scripts/remote-lab.py.
set -eu
cd "$(dirname "$0")/.."
python3 -B remote/test_workspace.py
# One at a time: each looks for what the one before left behind.
MUSTER_SSH=1 ./scripts/test.sh --no-parallel --filter 'RemoteSSHTests|RemoteLabTests' "$@"
