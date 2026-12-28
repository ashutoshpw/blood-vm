#!/bin/sh
# Sends the requests in tests/guest/api-requests and, to another VM each, those
# in tests/guest/api-devices, with small and with huge pages, to BloodVM and to Firecracker,
# both on Linux/KVM inside a nested host, and shows where the answers differ.
# Known differences are in tests/parity.expected.
set -eu
cd "$(dirname -- "$0")/.."
. tools/arch.sh
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
python3 -I tests/guest/boot-timer.py "$work/boot-timer"
python3 -I tools/nested/mkcpio.py "$work/initrd" bin=@dir dev=@dir proc=@dir sys=@dir tmp=@dir \
  dev/console=@node:5:1 bin/busybox="$BUSYBOX" bin/boot-timer="$work/boot-timer" init=tests/guest/init
python3 -I tools/nested/mkcpio.py "$work/devices-initrd" bin=@dir dev=@dir proc=@dir sys=@dir tmp=@dir \
  dev/console=@node:5:1 bin/busybox="$BUSYBOX" init=tests/guest/init extra.sh=tests/guest/devices.sh
module drivers/net/tun "$work/tun.ko"
python3 -I tests/config.py "$work" x x 2 > "$work/vm1.json"
head -c 1024 /dev/zero > "$work/small.img"
cat > "$work/script" <<'S'
[ ! -s /guest/tun.ko ] || insmod /guest/tun.ko; mkdir -p /dev/net; [ -e /dev/net/tun ] || mknod /dev/net/tun c 10 200
tunctl -t tap0 >/dev/null; ip addr add 172.16.0.1/24 dev tap0; ip link set tap0 up
sed 's/"mem_size_mib": 256}/"mem_size_mib": 256, "huge_pages": "2M"}/' /guest/api-devices > /guest/api-huge
for vmm in bloodvm firecracker; do for list in requests devices huge; do
  # The guest's memory and what it plugs, but not all it could plug.
  [ $list = huge ] && echo 270 > /proc/sys/vm/nr_hugepages || echo 0 > /proc/sys/vm/nr_hugepages
  echo "=== $vmm"; rm -rf /tmp/$vmm; mkdir /tmp/$vmm; cd /tmp/$vmm; sock=/tmp/$vmm/sock out=/tmp/$vmm/serial metrics=/tmp/$vmm/metrics
  $vmm --api-sock $sock --id my-vm --log-path /tmp/$vmm/log --show-level --boot-timer < /dev/null > stdout 2>&1 & pid=$!
  usleep 300000
  nc -l -p 5001 > /dev/null & listener=$!
  . /guest/api-client; . /guest/api-$list
  kill $listener 2>/dev/null
  grep -a forbidden stdout | sed "s|^|$vmm |"
  # The guest reacts to the power button, reports and powers off.
  for _ in $(seq 50); do kill -0 $pid 2>/dev/null || break; usleep 100000; done
  wait $pid; echo "$vmm exit status $?"
  for f in stdout log metrics serial; do sed "s/^/$vmm $f| /" $f; done
done; done
S
tools/nested/run.sh "$work/script" 100 guest/api-client=tests/guest/api-client guest/api-requests=tests/guest/api-requests guest/api-devices=tests/guest/api-devices \
  guest/devices-initrd="$work/devices-initrd" guest/tun.ko="$work/tun.ko" guest/test-initrd="$work/initrd" \
  guest/vm1.json="$work/vm1.json" guest/disk.img="$work/disk.img" guest/small.img="$work/small.img" > "$work/all"
[ $# = 0 ] || cp "$work/all" "$1"
python3 -I tests/parity.py "$work/all" tests/parity.expected
