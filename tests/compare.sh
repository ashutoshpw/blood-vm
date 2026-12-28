#!/bin/sh
# Compares how fast BloodVM and Firecracker start a VM, on the Linux machine it
# runs on. Needs /dev/kvm, python3 and a C compiler, and nothing else from this
# repository's tools. Usage: tests/compare.sh BLOODVM FIRECRACKER [RUNS]
#
# Both load the same 36 MB kernel through the same API calls, with their default
# security filters on, taking turns. The time ends when the guest's first
# instructions have printed a byte.
set -eu
cd "$(dirname -- "$0")/.."
[ -w /dev/kvm ] || { echo "needs write access to /dev/kvm" >&2; exit 1; }
runs=${3:-40}
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
python3 -I tests/tiny_kernel.py "$work/kernel" "$(uname -m)" $((36 << 20))
cc -O2 -w tests/instance.c -o "$work/instance"
echo "$(uname -srm), $(nproc) CPUs, $(sed -n 's/^model name.*: //p' /proc/cpuinfo | head -n 1)"
echo "$("$2" --version | head -n 1), $("$1" --version | head -n 1)"
for round in 1 2 3; do for vmm in "$1" "$2"; do
  name=$([ "$vmm" = "$1" ] && echo bloodvm || echo firecracker)
  echo "configured 50 ms before InstanceStart | $name | $("$work/instance" "$vmm" "$work/kernel" "$runs" 50000)"
  echo "launched, configured and started at once | $name | $("$work/instance" "$vmm" "$work/kernel" "$runs" 0 total)"
done; done | tee "$work/out"
python3 -I - "$work/out" <<'P'
import re, statistics, sys
medians = {}
for line in open(sys.argv[1]):
    case, name, result = line.split(" | ")
    found = re.search(r"median (\d+)", result)
    if not found or " 0 of " in result: sys.exit(f"{name} failed: {result}")
    medians.setdefault(case, {}).setdefault(name, []).append(int(found[1]))
print()
for case, by in medians.items():
    ours, theirs = (statistics.median(by[n]) for n in ("bloodvm", "firecracker"))
    print(f"{case}: BloodVM {ours / 1000:.2f} ms, Firecracker {theirs / 1000:.2f} ms, {theirs / ours:.1f}x")
P
