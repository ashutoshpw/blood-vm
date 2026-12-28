#!/bin/sh
# Runs the integration guest under BloodVM and under Firecracker, both on
# Linux/KVM inside a nested host, so differences show up side by side.
set -eu
cd "$(dirname -- "$0")/.."
. tools/arch.sh
tests/guest/build-vsock.sh
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
python3 -I tools/nested/mkcpio.py "$work/initrd" bin=@dir dev=@dir proc=@dir sys=@dir tmp=@dir \
  dev/console=@node:5:1 bin/busybox="$BUSYBOX" init=tests/guest/init \
  bin/vsock=.build/vsock-guest
for n in 1 2; do python3 -I tests/config.py "$work" /guest/Image /guest/test-initrd $n /guest > "$work/vm$n.json"; done
cat > "$work/script" <<'S'
serial=$(stat -c '%d0%i' /guest/disk.img | cut -c1-20)
vsock serve /guest/v.sock_52 &
# The host's side of the checks: calls into the guest while it runs.
call() { rm -f /guest/v.sock; { vsock call /guest/v.sock 1000000 8 70 && echo "[$1] ok vsock-host-side" || echo "[$1] not ok vsock-host-side"; } & }
for n in 1 2; do
  sed -i "s/SERIAL/$serial/" /guest/vm$n.json
  call "bloodvm $n"
  timeout 20 bloodvm --no-api --config-file /guest/vm$n.json < /dev/null 2>&1 | tr -d '\r' | grep -aE '^(ok|not ok) |^bloodvm|guest done|anic|crash|exit_code' | sed "s/^/[bloodvm $n] /"
  call "firecracker $n"
  timeout 20 firecracker --no-api --config-file /guest/vm$n.json < /dev/null 2>&1 | tr -d '\r' | grep -aE '^(ok|not ok) |guest done|anic|rror' | sed "s/^/[firecracker $n] /"
done
S
tools/nested/run.sh "$work/script" 50 guest/test-initrd="$work/initrd" guest/vm1.json="$work/vm1.json" guest/vm2.json="$work/vm2.json" guest/disk.img="$work/disk.img" guest/pmem.img="$work/pmem.img" bin/vsock=.build/vsock-guest > "$work/out"
cat "$work/out"
grep -c 'bloodvm.*guest done' "$work/out" | grep -qx 2 && [ "$(grep -c 'bloodvm.*exit_code=0' "$work/out")" = 2 ] && ! grep -qE 'bloodvm.*(not ok|crash|forbidden)' "$work/out" && echo PASS || { echo FAIL; exit 1; }
