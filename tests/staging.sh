#!/bin/sh
# Checks the VM that is built before InstanceStart asks for it: a changed
# configuration replaces it without leaving anything behind, a failure is
# reported by the start, and the guest gets the last configuration.
# Needs .build/bloodvm (tools/build-mac.sh) and the downloads in .assets.
set -eu
cd "$(dirname -- "$0")/.."
. tools/arch.sh
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
python3 -I tools/nested/mkcpio.py "$work/initrd" bin=@dir dev=@dir proc=@dir sys=@dir tmp=@dir \
  dev/console=@node:5:1 bin/busybox="$BUSYBOX" init=tests/guest/init
python3 -I tests/config.py "$work" x x 3 > /dev/null
head -c 100 /dev/urandom > "$work/bad"
kernel=$PWD/.assets/guest/vmlinux-6.1.188
fail=0
check() { name=$1; shift; if "$@"; then echo "ok $name"; else echo "not ok $name"; fail=1; fi; }
put() { curl -s -m 10 --unix-socket "$work/sock" -X PUT "http://localhost$1" -w '%{http_code}' -d "$2"; }
open_files() { lsof -p $vm 2>/dev/null | wc -l | tr -d ' '; }
threads() { ps -M $vm | wc -l | tr -d ' '; }
rss() { ps -o rss= -p $vm | tr -d ' '; }
boot_source() { put /boot-source "{\"kernel_image_path\": \"$1\", \"initrd_path\": \"$work/initrd\", \"boot_args\": \"console=ttyS0 reboot=k panic=1 quiet t.cpus=$2 t.disk=8192 t.serial=SERIAL\"}"; }

.build/bloodvm --api-sock "$work/sock" < /dev/null > "$work/out" 2>&1 & vm=$!
( sleep 40; kill $vm ) > /dev/null 2>&1 & timer=$!
for _ in $(seq 50); do [ -S "$work/sock" ] && break; sleep 0.1; done
idle=$(threads)
put /drives/data "{\"drive_id\": \"data\", \"is_root_device\": false, \"path_on_host\": \"$work/disk.img\"}" > /dev/null
put /entropy '{}' > /dev/null
echo precious > "$work/precious"
put /vsock "{\"guest_cid\": 3, \"uds_path\": \"$work/precious\"}" > /dev/null
boot_source "$kernel" 1 > /dev/null; sleep 0.3
check taken-vsock-path-kept grep -q precious "$work/precious"
put /vsock "{\"guest_cid\": 3, \"uds_path\": \"$work/v.sock\"}" > /dev/null; sleep 0.3
check staged test "$(threads)" -gt "$idle"
files=$(open_files) memory=$(rss)
for n in $(seq 20); do put /machine-config "{\"vcpu_count\": $((n % 2 + 1)), \"mem_size_mib\": 256}" > /dev/null; sleep 0.05; done
put /machine-config '{"vcpu_count": 1, "mem_size_mib": 256}' > /dev/null; sleep 0.3
now=$(open_files); echo "open files: $files, then $now"
check no-files-left test "$now" = "$files"
check no-memory-left test "$(rss)" -lt $((memory + 8000))
boot_source "$work/bad" 1 > /dev/null; sleep 0.2
boot_source "$kernel" 1 > /dev/null; sleep 0.3
: > "$work/empty"
put /pmem/p "{\"id\": \"p\", \"path_on_host\": \"$work/empty\"}" > /dev/null; sleep 0.2
files=$(open_files)
for n in 1 2 3 4 5; do put /actions '{"action_type": "InstanceStart"}' > /dev/null; done
check empty-pmem-closed test "$(open_files)" = "$files"
truncate -s 2097152 "$work/empty"
boot_source "$work/bad" 1 > /dev/null; sleep 0.2
check nothing-staged test "$(threads)" = "$idle"
got=$(put /actions '{"action_type": "InstanceStart"}')
check start-reports-failure sh -c 'case "$1" in *"Start microvm error"*400) ;; *) false ;; esac' x "$got"
boot_source "$kernel" 3 > /dev/null; sleep 0.2
# The change and the start arrive together, so the staged VM is out of date.
check change-with-start sh -c 'printf "%s" "$1" | nc -U -w 2 "$2" | grep -c "204 No Content\|HTTP/1.1 204" | grep -qx 2' x "$(
  for r in '/machine-config {"vcpu_count": 3, "mem_size_mib": 256}' '/actions {"action_type": "InstanceStart"}'; do
    body=${r#* }; printf 'PUT %s HTTP/1.1\r\nHost: x\r\nContent-Length: %d\r\n\r\n%s' "${r%% *}" ${#body} "$body"; done)" "$work/sock"
wait $vm || true; kill $timer 2> /dev/null || true
check guest-passes sh -c 'grep -aq "guest done" "$1" && grep -aq "ok cpus" "$1" && ! grep -aq "^not ok" "$1"' x "$work/out"
[ $fail = 0 ] && echo PASS || { grep -a "ok \|rror\|bloodvm" "$work/out"; echo FAIL; exit 1; }
