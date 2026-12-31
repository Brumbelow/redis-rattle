#!/usr/bin/env bash
# Runs a built test against real servers: `real.sh commands`, `cluster` or `sentinel`. The servers are its own, on ports
# from REDIS_PORT on, and end with it. REDIS_SERVER is the program, or else `redis-server`.
set -euo pipefail
test=$1
server=${REDIS_SERVER:-redis-server}
first=${REDIS_PORT:-17000}
build=${BUILD:-$(dirname "$0")/../build}
dir=$(mktemp -d)
pids=()

stop() {
  kill "${pids[@]}" 2>/dev/null || true
  wait 2>/dev/null || true
  rm -rf "$dir"
}
trap stop EXIT

# Starts a server on a port, with more settings from the arguments, one line each.
start() {
  local port=$1 home=$dir/$1
  mkdir "$home"
  touch "$home/users"
  printf '%s\n' "port $port" 'bind 127.0.0.1' "dir $home" "${@:2}" >"$home/conf"
  "$server" "$home/conf" ${mode:-} >"$home/log" 2>&1 &
  pids+=($!)
  for _ in $(seq 100); do
    if (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null; then return; fi
    sleep 0.05
  done
  cat "$home/log" >&2
  exit 1
}

urls=()
case $test in
  commands)
    for port in $first $((first + 1)); do
      start "$port" 'save ""' "aclfile $dir/$port/users" "unixsocket $dir/$port/socket" \
        'enable-debug-command yes' 'enable-module-command yes' 'repl-diskless-sync-delay 0'
    done
    urls=("redis://127.0.0.1:$first" "$dir/$first/socket" "redis://127.0.0.1:$((first + 1))")
    ;;
  cluster)
    for port in $(seq $((first + 10)) $((first + 15))); do
      start "$port" 'save ""' 'cluster-enabled yes' 'cluster-node-timeout 2000' 'repl-diskless-sync-delay 0'
      urls+=("redis://127.0.0.1:$port")
    done
    ;;
  sentinel)
    for port in $((first + 20)) $((first + 21)); do
      start "$port" 'save ""' 'repl-diskless-sync-delay 0'
      urls+=("redis://127.0.0.1:$port")
    done
    for port in $((first + 22)) $((first + 23)); do
      mode=--sentinel start "$port"
      urls+=("redis://127.0.0.1:$port")
    done
    ;;
esac
"$build/$test" "${urls[@]}"
