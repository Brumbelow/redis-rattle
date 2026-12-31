#!/usr/bin/env bash
# Runs a built test against real servers: `real.sh commands`, `asynchronous`, `cluster`, `sentinel` or `tls`. The
# servers are its own, on ports from REDIS_PORT on, and end with it. REDIS_SERVER is the program, or else
# `redis-server`. They load the modules in the folder REDIS_MODULES, if there are any.
set -euo pipefail
test=$1
server=${REDIS_SERVER:-redis-server}
first=${REDIS_PORT:-17000}
modules=${REDIS_MODULES:-/usr/lib/redis/modules}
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
  if [ -d "$modules" ] && [ ! "${mode:-}" ]; then
    printf 'loadmodule %s\n' "$modules"/*.so >>"$home/conf"
  fi
  "$server" "$home/conf" ${mode:-} >"$home/log" 2>&1 &
  pids+=($!)
  for _ in $(seq 100); do
    if (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null; then return; fi
    sleep 0.05
  done
  cat "$home/log" >&2
  exit 1
}

# certificate NAME ISSUER DAYS EXTENSION signs a key for NAME.
certificate() {
  openssl req -newkey rsa:2048 -nodes -keyout "$dir/$1.key" -subj "/CN=$1" -out "$dir/$1.csr" 2>/dev/null
  openssl x509 -req -in "$dir/$1.csr" -CA "$dir/$2.crt" -CAkey "$dir/$2.key" -CAcreateserial -days "$3" \
    -extfile <(echo "$4") -out "$dir/$1.crt" 2>/dev/null
}

# A cluster's bus is open only to this machine. Later versions of Redis want to be told that this is meant.
bus=
if grep -q cluster-bus-port-protected-mode "$(command -v "$server")"; then
  bus='cluster-bus-port-protected-mode no'
fi

urls=()
case $test in
  commands)
    for port in $first $((first + 1)); do
      start "$port" 'save ""' "aclfile $dir/$port/users" "unixsocket $dir/$port/socket" \
        'enable-debug-command yes' 'enable-module-command yes' 'repl-diskless-sync-delay 0'
    done
    urls=("redis://127.0.0.1:$first" "$dir/$first/socket" "redis://127.0.0.1:$((first + 1))")
    ;;
  asynchronous)
    start "$first" 'save ""' "unixsocket $dir/$first/socket" 'enable-debug-command yes'
    urls=("redis://127.0.0.1:$first" "$dir/$first/socket")
    ;;
  cluster)
    for port in $(seq $((first + 10)) $((first + 15))); do
      start "$port" 'save ""' 'cluster-enabled yes' 'cluster-node-timeout 2000' 'repl-diskless-sync-delay 0' \
        "$bus"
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
  tls)
    for name in authority other; do
      openssl req -x509 -newkey rsa:2048 -nodes -keyout "$dir/$name.key" -subj "/CN=$name" -days 2 \
        -out "$dir/$name.crt" 2>/dev/null
    done
    places='subjectAltName=DNS:localhost,IP:127.0.0.1'
    certificate server authority 2 "$places"
    certificate client authority 2 'extendedKeyUsage=clientAuth'
    # A certificate can't end before it starts, so this one ends as it starts.
    certificate expired authority 0 "$places"
    openssl rsa -aes256 -passout pass:open -in "$dir/client.key" -out "$dir/locked.key" 2>/dev/null
    mkdir "$dir/authorities"
    cp "$dir/authority.crt" "$dir/authorities"
    openssl rehash "$dir/authorities"
    secure() {
      echo "tls-cert-file $dir/$1.crt"
      echo "tls-key-file $dir/$1.key"
      echo "tls-ca-cert-file $dir/authority.crt"
      echo "tls-auth-clients $2"
    }
    # start_tls PORT CERTIFICATE CLIENTS SETTING.. leaves a server only a port with TLS.
    start_tls() {
      mapfile -t settings < <(secure "$2" "$3")
      start "$1" 'port 0' "tls-port $1" "${settings[@]}" "${@:4}"
    }
    port=$((first + 30))
    start_tls "$port" server no 'save ""' 'tls-replication yes' 'enable-debug-command yes'
    start_tls $((port + 1)) server yes 'save ""'
    start_tls $((port + 2)) expired no 'save ""'
    start $((port + 3)) 'save ""'
    mode=--sentinel start_tls $((port + 4)) server no 'tls-replication yes' "sentinel monitor main 127.0.0.1 $port 1"
    for node in $((port + 5)) $((port + 6)) $((port + 7)); do
      start_tls "$node" server no 'save ""' 'cluster-enabled yes' 'tls-cluster yes'
    done
    urls=("$dir" $(seq "$port" $((port + 7))))
    ;;
esac
"$build/$test" "${urls[@]}"
