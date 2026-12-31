#!/usr/bin/env bash
# Proves the library and programs that use it, and builds those: build/tour, or build/NAME for each .rt file that it is
# given. With --unproved it leaves the proofs out. Programs behind --tls can use the `redis_tls` crate, which needs a C
# compiler and OpenSSL's headers.
# RATTLE is the `rattle` folder of a bootstrapped checkout of Rattle. The proofs of its library are made once, and
# kept in RATTLE_PROOFS.
set -euo pipefail
cd "$(dirname "$0")"

rattle=$(realpath "${RATTLE:-../rattle/rattle}")
compiler=${RATTLE_COMPILER:-$rattle/build/rattle}
libraries=${RATTLE_LIBRARIES:-$rattle/build/stage5}
crates=(core os access heap global alloc std)
[ -x "$compiler" ] || { echo "error: $compiler is missing. Set RATTLE, and see the README." >&2; exit 1; }
proved=1 tls='' programs=()
# Which programs can use TLS.
declare -A secret
for word; do
  case $word in
    --unproved) proved= ;;
    --tls) tls=1 ;;
    *)
      [ -f "$word" ] || { echo "usage: build.sh [--unproved] [PROGRAM.rt..] [--tls PROGRAM.rt..]" >&2; exit 64; }
      programs+=("$word") secret[$(basename "$word" .rt)]=$tls
      ;;
  esac
done
[ ${#programs[@]} -gt 0 ] || programs=(examples/tour.rt)
set -- "${programs[@]}"

export LC_ALL=C
mkdir -p build

# step NAME CRATE OUTPUT ARGUMENT.. runs one of the compiler's steps.
step() {
  "$compiler" "$1" --library-crates "$(IFS=,; echo "${crates[*]}")" --crate-name "$2" --output "$3" "${@:4}"
}

# interfaces CRATE..
interfaces() {
  local crate
  for crate; do
    printf '%s\n' --interface "$libraries/$crate.interface" --codegen-interface "$libraries/$crate.codegen-interface"
  done
}

bodies=() objects=()
for crate in "${crates[@]}"; do
  bodies+=("$libraries/$crate.bodies")
  objects+=("$libraries/$crate.object")
done
mapfile -t below < <(interfaces "${crates[@]}")
with_redis=("${below[@]}" --interface build/redis.rti --codegen-interface build/redis.rtc)

step interface redis build/redis.rti --codegen-output build/redis.rtc "${below[@]}" src/lib.rt
step bodies redis build/redis.rtb "${below[@]}" src/lib.rt
with_tls=("${with_redis[@]}" --interface build/redis_tls.rti --codegen-interface build/redis_tls.rtc)
if [ "$tls" ]; then
  step interface redis_tls build/redis_tls.rti --codegen-output build/redis_tls.rtc "${with_redis[@]}" tls/src/lib.rt
  step bodies redis_tls build/redis_tls.rtb "${with_redis[@]}" tls/src/lib.rt
fi

# take PROGRAM sets what its steps need.
take() {
  name=$(basename "$1" .rt)
  ours=(build/redis) above=("${with_redis[@]}")
  if [ "${secret[$name]:-}" ]; then
    ours+=(build/redis_tls) above=("${with_tls[@]}")
  fi
}

for program; do
  take "$program"
  step bodies "$name" "build/$name.rtb" "${above[@]}" "$program"
done

if [ ! "$proved" ] || [ "$tls" ]; then
  step object redis build/redis.rto -O3 build/redis.rtb "${bodies[@]}"
fi
if [ "$tls" ]; then
  step object redis_tls build/redis_tls.rto -O3 build/redis_tls.rtb build/redis.rtb "${bodies[@]}"
fi

# compile makes the object of the program that was taken, and its C part if it has one.
compile() {
  step object "$name" "build/$name.rto" -O3 "build/$name.rtb" "${ours[@]/%/.rtb}" "${bodies[@]}"
  image=()
  if [ "${secret[$name]:-}" ]; then
    step imports "$name" "build/$name.imports.o" "${objects[@]}" "${ours[@]/%/.rto}" "build/$name.rto"
    "${CC:-cc}" -O2 -Wall -Wextra "build/$name.imports.o" tls/src/openssl.c -o "build/$name.image" -lssl -lcrypto
    image=(--image "build/$name.image" --foreign-stack 262144)
  fi
}

if [ ! "$proved" ]; then
  for program; do
    take "$program"
    compile
    step link "$name" "build/$name" --unproved "${image[@]}" "${objects[@]}" "${ours[@]/%/.rto}" "build/$name.rto"
    chmod +x "build/$name"
    echo "built build/$name, unproved"
  done
  exit
fi

# The rest does by hand what Rattle's rules for Bazel do.

root=$PWD
hash=$(sha256sum "$compiler")
proofs=$(realpath -m "${RATTLE_PROOFS:-$rattle/build/proofs}")/${hash:0:16}
mkdir -p "$proofs"

# Prints the name and the folder of each library in some of the logics of bazel/BUILD.bazel.
logic() {
  local name
  for name; do
    sed -En "/name = \"$name\"/,/^\)/ s|.*\"//(.*)\": \"(\w+)\".*|\2 \1|p" "$rattle/bazel/BUILD.bazel"
  done | sed -E 's| antt:std$| antt/lib|; s| antt:text$| antt/lib/native-text|; s| antt:(native\|reals)$| antt/lib/\1|
    s| antt:| antt/port/|; s| logic/linux/table$| build/call-table|'
}

# check_logic NAME LOGIC.. checks libraries of the logic, and lists the options for them in NAME.options.
check_logic() {
  local name=$1 library folder
  : > "$proofs/$name.hashes"
  printf '%s\n' --threads 8 --logic-hashes "$proofs/$name.hashes" --checked-logic "$proofs/$name" > "$proofs/$name.options"
  while read -r library folder; do
    folder=$rattle/$folder/src
    (cd "$folder" && find -L . -name '*.antt' -printf '%P\n' | sort) |
      xargs bash "$rattle/bazel/hash_library.sh" "$library" "$folder" >> "$proofs/$name.hashes"
    printf '%s\n' --logic "$library=$folder" >> "$proofs/$name.options"
  done < <(logic "${@:2}")
  grep -v -e --checked-logic -e "^$proofs/$name\$" "$proofs/$name.options" |
    xargs -d '\n' "$compiler" logic --crate-name "$name" --output "$proofs/$name"
}

# antt OPTION FOLDER [PREFIX] lists the .antt files of a folder, if it exists.
antt() {
  [ ! -e "$2" ] || find -L "$2" -name '*.antt' -printf "$1\n${3:-}%P=%p\n"
}

contracts() {
  local crate
  for crate; do printf '%s\n' --contracts "$proofs/$crate.contracts"; done
}

# prove_library CRATE DEPTH UNPROVED DEPENDENCY.. takes what the crate's BUILD.bazel says.
prove_library() {
  local crate=$1 folder=$rattle/library/$1 module options=()
  mapfile -t options < <(cat "$proofs/logic.options"; interfaces "${@:4}"; contracts "${@:4}"
    [ "$2" = - ] || printf '%s\n' --max-type-depth "$2")
  local specs=()
  mapfile -t specs < <(antt --antt "$folder/specs"; antt --antt "$folder/proofs/Impls" ../proofs/Impls/
    [ ! -e "$folder/proofs/Impls.antt" ] || printf '%s\n' --antt "../proofs/Impls.antt=$folder/proofs/Impls.antt")
  step contracts "$crate" "$proofs/$crate.contracts" "${options[@]}" "${specs[@]}" --untracked "$folder/src/lib.rt"

  mapfile -t specs < <(contracts "$crate"; antt --antt "$folder/proofs"
    for module in $3; do printf '%s\n' --unproved-module "$module"; done)
  step theorem "$crate" "$proofs/$crate.theorem" "${options[@]}" "${specs[@]}" --sliced --untracked "$folder/src/lib.rt"
}

# once NAME COMMAND.. runs a command unless it has succeeded before.
once() {
  [ ! -e "$proofs/$1.done" ] || return 0
  echo "proving Rattle's library: $1"
  "${@:2}"
  rm -rf "$proofs/$1".*.cache
  touch "$proofs/$1.done"
}

cd "$rattle"
stated=(compiler_logic stated_logic logic)
once logic check_logic logic "${stated[@]}"
once linux check_logic linux "${stated[@]}" linux_logic
once core prove_library core 2 "any-outline-unproved mem-unproved object-unproved slice-disjoint-unproved"
once os prove_library os 1 "" core
once access prove_library access 0 "" core os
once heap prove_library heap 4 "" core os access
once global prove_library global - "" core
once alloc prove_library alloc 6 "alloc-unproved object-unproved vec-unproved" core global
once std prove_library std 9 "error-unproved object-unproved rc-object-counts-unproved string-unproved sync-arc-object-counts-unproved" \
  core os access heap global alloc
cd "$root"

mapfile -t options < <(cat "$proofs/logic.options"; contracts "${crates[@]}")
mapfile -t specs < <(antt --antt specs)
step contracts redis build/redis.contracts "${options[@]}" "${below[@]}" "${specs[@]}" --untracked src/lib.rt
options+=(--contracts build/redis.contracts)
mapfile -t answers < <(antt --antt proofs)
step theorem redis build/redis.theorem "${options[@]}" "${below[@]}" "${answers[@]}" --untracked src/lib.rt
if [ "$tls" ]; then
  step contracts redis_tls build/redis_tls.contracts "${options[@]}" "${with_redis[@]}" --untracked tls/src/lib.rt
  step theorem redis_tls build/redis_tls.theorem "${options[@]}" --contracts build/redis_tls.contracts \
    "${with_redis[@]}" --untracked tls/src/lib.rt
fi

mapfile -t theorems < <(printf "$proofs/%s.theorem\n" "${crates[@]}")
mapfile -t linux < <(cat "$proofs/linux.options"; printf -- '--bodies\n%s\n' "${bodies[@]}")
for program; do
  take "$program"
  image=() stated=()
  if [ "${secret[$name]:-}" ]; then
    stated=(--contracts build/redis_tls.contracts)
  fi
  step theorem "$name" "build/$name.theorem" "${options[@]}" "${stated[@]}" "${above[@]}" --untracked "$program"
  mapfile -t mine < <(printf -- '--bodies\n%s\n' "${ours[@]/%/.rtb}" "build/$name.rtb")
  if [ "${secret[$name]:-}" ]; then
    compile
    # That the C is safe is assumed. The verdict lists it in build/NAME.axioms.
    image+=(--axiom 'redis_tls::*')
  fi
  step verdict "$name" "build/$name" -O3 "${image[@]}" "${linux[@]}" "${mine[@]}" "${theorems[@]}" \
    "${ours[@]/%/.theorem}" "build/$name.theorem"
  chmod +x "build/$name"
  echo "proved and built build/$name"
done
