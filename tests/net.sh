#!/bin/sh
# Moves real traffic between a guest and a Linux/KVM host's tap interface, both
# ways, under BloodVM and under Firecracker, first without and then with rate
# limits on every device. Usage: tests/net.sh [BULK_MIB]
set -eu
cd "$(dirname -- "$0")/.."
. tools/arch.sh
bulk=${1:-32}
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
python3 -I tools/nested/mkcpio.py "$work/initrd" bin=@dir dev=@dir proc=@dir sys=@dir tmp=@dir \
  dev/console=@node:5:1 bin/busybox="$BUSYBOX" init=tests/guest/init extra.sh=tests/guest/net.sh
module drivers/net/tun "$work/tun.ko"
# 4 MiB with an MBR whose one partition has PARTUUID b100d001-01.
python3 -I - "$work/root.img" <<'P'
import struct, sys
disk = bytearray(4 << 20)
struct.pack_into("<I", disk, 440, 0xb100d001)
struct.pack_into("<B3sB3sII", disk, 446, 0, b"", 0x83, b"", 2048, 4096)
disk[510:512] = b"\x55\xaa"
open(sys.argv[1], "wb").write(disk)
P
python3 -I tests/net_config.py free "$bulk" > "$work/free.json"
python3 -I tests/net_config.py limited > "$work/limited.json"
if [ $ARCH = x86_64 ]; then python3 -I tests/tiny_kernel.py "$work/idle" $ARCH idle-net; else python3 -I tests/guest/bare.py idle-net "$work/idle"; fi
echo '{"boot-source": {"kernel_image_path": "/guest/idle"}, "drives": [], "machine-config": {"vcpu_count": 1, "mem_size_mib": 128},
  "network-interfaces": [{"iface_id": "eth0", "host_dev_name": "tap0"}]}' > "$work/idle.json"
cat > "$work/script" <<S
bulk=$bulk
S
cat >> "$work/script" <<'S'
[ ! -s /guest/tun.ko ] || insmod /guest/tun.ko
ls /dev/net/tun >/dev/null || { mkdir -p /dev/net; mknod /dev/net/tun c 10 200; }
tunctl -t tap0 >/dev/null; ip addr add 172.16.0.1/24 dev tap0; ip link set tap0 up
seq 1 300000 > /tmp/blob
result() { if "$@" >/dev/null 2>&1; then echo "ok $name"; else echo "not ok $name"; fi; }
run() {
  nc -l -p 5001 > /tmp/up & nc -l -p 5002 < /tmp/blob & 
  nc -l -p 5003 > /dev/null & { dd if=/dev/zero bs=64k count=$((bulk * 16)) 2>/dev/null | nc -l -p 5004; } &
  { sleep 0.8; name=host-ping; result ping -c 5 -i 0.05 -W 2 172.16.0.2
    for _ in $(seq 200); do nc 172.16.0.2 5005 < /tmp/blob 2>/dev/null && break; usleep 50000; done; } &
  timeout 25 "$@" < /dev/null 2>&1 | tr -d '\r' | grep -aE '^(ok|not ok) |^net-|^bloodvm|guest done|anic|rror'
  name=host-received; result cmp /tmp/blob /tmp/up
  killall nc 2>/dev/null; sleep 0.1
}
for c in free limited; do
  run bloodvm --no-api --config-file /guest/$c.json 2>&1 | sed "s/^/[bloodvm $c] /"
  run firecracker --no-api --config-file /guest/$c.json 2>&1 | sed "s/^/[firecracker $c] /"
done
# Frames wait for a guest that has no queue to receive them.
bloodvm --no-api --config-file /guest/idle.json < /dev/null > /dev/null 2>&1 & vm=$!
ticks() { awk '{ print $14 + $15 }' /proc/$vm/stat; }
sleep 0.5; ping -c 1 -W 1 172.16.0.2 > /dev/null 2>&1
before=$(ticks); sleep 1; used=$(($(ticks) - before))
name=no-queue-no-work; result test $used -lt 20 | sed 's/^/[bloodvm idle] /'
# Starts that fail because that VM has the tap leave nothing open.
bloodvm --api-sock /tmp/sock < /dev/null > /dev/null 2>&1 & other=$!
request() { { printf 'PUT %s HTTP/1.1\r\nHost: x\r\nContent-Length: %d\r\n\r\n%s' "$1" ${#2} "$2"; usleep 60000; } | timeout 5 nc local:/tmp/sock > /tmp/answer; }
usleep 300000
request /boot-source '{"kernel_image_path": "/guest/Image"}'
request /network-interfaces/eth0 '{"iface_id": "eth0", "host_dev_name": "tap0"}'
for _ in 1 2 3; do request /actions '{"action_type": "InstanceStart"}'; done
name=busy-tap-refused; result grep -q 'HTTP/1.1 400' /tmp/answer | sed 's/^/[bloodvm busy] /'
name=busy-tap-closed; result test "$(ls -l /proc/$other/fd | grep -c net/tun)" = 0 | sed 's/^/[bloodvm busy] /'
kill $vm $other
S
tools/nested/run.sh "$work/script" 110 guest/test-initrd="$work/initrd" guest/tun.ko="$work/tun.ko" guest/root.img="$work/root.img" guest/idle="$work/idle" guest/idle.json="$work/idle.json" \
  guest/free.json="$work/free.json" guest/limited.json="$work/limited.json" > "$work/out"
cat "$work/out"
grep -c 'bloodvm.*guest done' "$work/out" | grep -qx 2 && ! grep -q 'bloodvm.*not ok' "$work/out" && echo PASS || { echo FAIL; exit 1; }
