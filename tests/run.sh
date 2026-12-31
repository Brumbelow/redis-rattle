#!/usr/bin/env bash
# Builds the tests and runs them. `checks` needs only server.py, which can misbehave. The others run every command,
# async code, a cluster, a failover and TLS on servers of their own, and need `redis-server` 7 or later, or the program
# at REDIS_SERVER. The one for TLS also needs OpenSSL, its headers and a C compiler.
# Arguments go to build.sh.
set -euo pipefail
cd "$(dirname "$0")/.."

real=()
if command -v "${REDIS_SERVER:-redis-server}" >/dev/null; then
  real=(tests/commands.rt tests/asynchronous.rt tests/cluster.rt tests/sentinel.rt)
else
  echo "There is no redis-server, so only the stand-in is used." >&2
fi
./build.sh "$@" tests/checks.rt "${real[@]}" ${real:+--tls tests/tls.rt}

coproc server { exec python3 tests/server.py; }
read -r port <&"${server[0]}"
build/checks "redis://127.0.0.1:$port" --stand-in
for test in "${real[@]}"; do
  tests/real.sh "$(basename "$test" .rt)"
done
[ ! "${real:-}" ] || tests/real.sh tls
