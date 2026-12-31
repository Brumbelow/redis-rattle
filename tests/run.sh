#!/usr/bin/env bash
# Runs the checks against the server at REDIS_URL, or against server.py if that isn't set. They write keys that start
# with `check:`. Arguments go to build.sh.
set -euo pipefail
cd "$(dirname "$0")/.."

./build.sh "$@" tests/checks.rt
if [ -n "${REDIS_URL:-}" ]; then
  exec build/checks "$REDIS_URL"
fi
coproc server { exec python3 tests/server.py; }
read -r port <&"${server[0]}"
build/checks "redis://127.0.0.1:$port" --stand-in
