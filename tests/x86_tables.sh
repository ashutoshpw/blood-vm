#!/bin/sh
# Examines the tables made for x86-64 guests with a parser that shares nothing
# with the monitor. Usage: tests/x86_tables.sh [VMLINUX|BZIMAGE...]
set -eu
cd "$(dirname -- "$0")/.."
root=$PWD
work=$root/.build/x86dump; rm -rf "$work"; mkdir -p "$work"
cp -R vmm tests/x86dump "$work"
sed 's/members: .*/members: ["vmm", "x86dump"]/' workspace.blood > "$work/workspace.blood"
(cd "$work" && blood build x86dump.main -o "$work/dump")
python3 -I tests/x86_samples.py "$work"
for kernel in "$work/pvh" "$work/bzimage" "$@"; do
  "$work/dump" "$kernel" "$work/low.bin" 2> "$work/out"
  python3 -I tests/x86_tables.py "$kernel" "$work/low.bin" "$work/out"
done
