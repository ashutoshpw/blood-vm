#!/bin/sh
# Runs bare-metal guests on this machine that do what Linux never does. Needs
# .build/bloodvm (tools/build-mac.sh).
set -eu
cd "$(dirname -- "$0")/.."
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
fail=0
check() { name=$1; shift; if "$@"; then echo "ok $name"; else echo "not ok $name"; fail=1; fi; }
# start NAME: runs the guest with an API until it ends or ten seconds pass.
start() {
  python3 -I tests/guest/bare.py "$1" "$work/image"
  echo "{\"drives\": [], \"boot-source\": {\"kernel_image_path\": \"$work/image\"}, \"machine-config\": {\"vcpu_count\": 2, \"mem_size_mib\": 128}}" > "$work/vm.json"
  .build/bloodvm --api-sock "$work/$1.sock" --config-file "$work/vm.json" --log-path "$work/log" < /dev/null > "$work/out" 2>&1 & vm=$!
  ( sleep 10; kill -9 $vm ) > /dev/null 2>&1 & timer=$!
}
finish() { rc=0; wait $vm || rc=$?; { kill $timer; wait $timer; } 2> /dev/null || true; }
state() { curl -s -m 5 --unix-socket "$work/again.sock" -X PATCH http://localhost/vm -w '%{http_code}' -d "{\"state\": \"$1\"}"; }

: > "$work/log"
start again
for _ in $(seq 50); do grep -aq '^[01]' "$work/out" && break; sleep 0.1; done
check cpu-already-on grep -aq '^1' "$work/out"
check pause-with-a-cpu-turned-on-twice test "$(state Paused)" = 204
check resume test "$(state Resumed)" = 204
finish
check exit-with-a-cpu-turned-on-twice test $rc = 0
start top
finish
check program-counter-wraps test $rc = 0
[ $fail = 0 ] && echo PASS || { cat "$work/out"; echo FAIL; exit 1; }
