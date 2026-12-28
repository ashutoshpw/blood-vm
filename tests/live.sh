#!/bin/sh
# Snapshots VMs that keep writing to memory, and compares how long the guest finds
# itself standing still with Firecracker. Snapshots prepared while the guest ran are
# checked byte by byte. Usage: tests/live.sh [RUNS] [DIR...]
set -eu
cd "$(dirname -- "$0")/.."
. tools/arch.sh
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
tools/cross/clang --target=$ARCH-linux-musl -static -O2 -s tests/live.c -o "$work/live"
tools/cross/clang --target=$ARCH-linux-musl -static -O2 -s tests/guest/busy.c -o "$work/busy"
python3 -I tools/nested/mkcpio.py "$work/initrd" dev=@dir dev/console=@node:5:1 init="$work/busy"
runs=${1:-7}; [ $# = 0 ] || shift
cat > "$work/script" <<S
for dir in ${*:-/tmp}; do for rate in ${RATES:-0 5 -1}; do
  echo "\$rate writes per ms, files in \$dir"
  live $runs 512 '{"kernel_image_path":"/guest/Image","initrd_path":"/guest/busy","boot_args":"console=ttyS0 quiet reboot=k panic=1 MIB=200 WINDOW=64 RATE='\$rate'"}' \$dir ${MONITORS:-bloodvm+ahead bloodvm firecracker} || echo "not ok"
done; done
echo finished
S
L1_MIB=3072 tools/nested/run.sh "$work/script" 400 bin/live="$work/live" guest/busy="$work/initrd" > "$work/out" 2>&1 || true
grep -aE '^live|writes per|not ok|error|finished|panic|Killed' "$work/out"
grep -q '^finished' "$work/out" && ! grep -q 'not ok' "$work/out" && echo PASS || { echo FAIL; exit 1; }
