#!/bin/sh
# Boots a real guest on this machine's hypervisor and checks it from inside.
# Needs .build/bloodvm (tools/build-mac.sh) and the downloads in .assets.
set -eu
cd "$(dirname -- "$0")/.."
. tools/arch.sh
tests/guest/build-vsock.sh
work=$(mktemp -d); trap 'kill $echo; wait $echo 2>/dev/null || true; rm -rf "$work"' EXIT
.build/vsock-host serve "$work/v.sock_52" & echo=$!
# macOS takes its time over the first run of a new binary.
until [ -S "$work/v.sock_52" ]; do sleep 0.01; done
pack() {
  out=$1; shift
  python3 -I tools/nested/mkcpio.py "$out" bin=@dir dev=@dir proc=@dir sys=@dir tmp=@dir \
    dev/console=@node:5:1 bin/busybox="$BUSYBOX" init=tests/guest/init "$@"
}
pack "$work/initrd" bin/vsock=.build/vsock-guest
pack "$work/lonely-initrd"
fail=0
for cpus in 1 4; do
  python3 -I tests/config.py "$work" "$PWD/.assets/guest/vmlinux-6.1.188" "$work/initrd" $cpus > "$work/vm.json"
  rm -f "$work/v.sock"
  ( .build/bloodvm --no-api --config-file "$work/vm.json" < /dev/null > "$work/log" 2>&1 & vm=$!
    ( sleep 15; kill $vm ) > /dev/null 2>&1 & timer=$!
    .build/vsock-host call "$work/v.sock" 1000000 8 70 > "$work/host" 2>&1 && echo "ok vsock-host-side" >> "$work/host" || echo "not ok vsock-host-side" >> "$work/host"
    wait $vm || true; kill $timer 2>/dev/null ) 2>/dev/null || true
  cat "$work/host" >> "$work/log"
  tr -d '\r' < "$work/log" | grep -aE '^(ok|not ok) |^bloodvm' | sed "s/^/[$cpus vcpu] /"
  grep -aq 'guest done' "$work/log" && ! grep -aq '^not ok' "$work/log" || { fail=1; tail -20 "$work/log"; }
done
python3 -I tests/config.py "$work" "$PWD/.assets/guest/vmlinux-6.1.188" "$work/lonely-initrd" 1 > "$work/vm.json"
rm -f "$work/v.sock"
if python3 -I tests/stalled-reader.py 15 "$work/errors" .build/bloodvm --no-api --config-file "$work/vm.json"; then echo "ok stalled-console"; else echo "not ok stalled-console"; cat "$work/errors"; fail=1; fi
rm -f "$work/v.sock"
python3 -I tests/terminal.py .build/bloodvm --no-api --config-file "$work/vm.json" || fail=1
# lacks FIELD PLACE JSON: checks that a configuration without FIELD is refused.
lacks() {
  echo "$3" > "$work/lacking.json"
  if .build/bloodvm --no-api --config-file "$work/lacking.json" < /dev/null 2>&1 | grep -q "missing field \`$1\` at $2"; then echo "ok $1-required"; else echo "not ok $1-required"; fail=1; fi
}
lacks drives "line 1 column 43" '{"boot-source": {"kernel_image_path": "x"}}'
lacks boot-source "line 1 column 14" '{"drives": []}'
# More input than the serial port holds waits until the guest has read it.
cat > "$work/extra.sh" <<'S'
stty -echo; echo "guest typing"
check typed test "$(timeout 8 head -n 3000 | md5sum)" = "$(seq 3000 | md5sum)"
S
python3 -I tools/nested/mkcpio.py "$work/initrd" bin=@dir dev=@dir proc=@dir sys=@dir tmp=@dir \
  dev/console=@node:5:1 bin/busybox="$BUSYBOX" init=tests/guest/init extra.sh="$work/extra.sh"
echo "{\"drives\": [], \"boot-source\": {\"kernel_image_path\": \"$PWD/.assets/guest/vmlinux-6.1.188\", \"initrd_path\": \"$work/initrd\",
  \"boot_args\": \"console=ttyS0 reboot=k panic=1 quiet t.cpus=1\"}, \"machine-config\": {\"vcpu_count\": 1, \"mem_size_mib\": 256}, \"entropy\": {}}" > "$work/typed.json"
: > "$work/log"
( for _ in $(seq 100); do grep -q 'guest typing' "$work/log" && break; sleep 0.05; done; sleep 0.1; seq 3000 ) |
  .build/bloodvm --no-api --config-file "$work/typed.json" > "$work/log" 2>&1 || true
grep -a 'ok typed' "$work/log" | sed 's/^/[input] /'
grep -aq '^ok typed' "$work/log" || { fail=1; tail -20 "$work/log"; }
[ $fail = 0 ] && echo PASS || { echo FAIL; exit 1; }
