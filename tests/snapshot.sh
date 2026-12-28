#!/bin/sh
# Snapshots a busy guest with every device through the API and checks that new
# processes go on with it.
# Usage: tests/snapshot.sh [kvm]; `kvm` runs it on Linux in the nested host.
set -eu
cd "$(dirname -- "$0")/.."
. tools/arch.sh
tests/guest/build-vsock.sh
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
python3 -I tools/nested/mkcpio.py "$work/initrd" bin=@dir dev=@dir proc=@dir sys=@dir tmp=@dir \
  dev/console=@node:5:1 bin/busybox="$BUSYBOX" init=tests/guest/init bin/vsock=.build/vsock-guest
# config CPUS KERNEL INITRD GUEST_DIR: the second VM tracks dirty pages.
config() {
  python3 -I tests/config.py "$work" "$2" "$3" "$1" "$4" t.count=170 | sed "s/ t.serial=[0-9A-Z]*/ t.serial=SERIAL/
    s/\"path_on_host\": \"[^\"]*disk.img\"/&, \"rate_limiter\": {\"ops\": {\"size\": 100000, \"refill_time\": 1000}}/
    $([ "$1" = 1 ] || echo 's/"vcpu_count"/"track_dirty_pages": true, "vcpu_count"/')
    $([ "$4" != /tmp/w ] || echo 's/"entropy"/"network-interfaces": [{"iface_id": "eth0", "host_dev_name": "tap0"}], "mmds-config": {"network_interfaces": ["eth0"]}, "entropy"/')" > "$work/vm$1.json"
}
if [ "${1:-}" = kvm ]; then
  for n in 1 2; do config $n /guest/Image /guest/test-initrd /tmp/w; done
  high=
  if [ $ARCH = x86_64 ]; then
    sed 's/"mem_size_mib": 256/"mem_size_mib": 3584/; s/ t.memory=1//' "$work/vm2.json" > "$work/vm3.json"
    high="guest/vm3.json=$work/vm3.json"
  fi
  module drivers/net/tun "$work/tun.ko"
  tools/cross/clang --target=$ARCH-linux-musl -static -O1 tests/uffd_handler.c -o "$work/uffd"
  { cat <<'S'
[ ! -s /guest/tun.ko ] || insmod /guest/tun.ko; ls /dev/net/tun >/dev/null || { mkdir -p /dev/net; mknod /dev/net/tun c 10 200; }
# One address for both: the guest won't ask again which its neighbour has.
for t in 0 1; do tunctl -t tap$t > /dev/null; ifconfig tap$t hw ether 06:00:ac:10:00:01; ip link set tap$t up; done
mkdir -p /tmp/w; mv /guest/*.img /guest/vm*.json /tmp/w; cd /tmp/w; BLOODVM=bloodvm VSOCK=vsock UFFD=/guest/uffd
use_tap() { ip addr flush dev tap$((1 - $1)); ip link set tap$1 up; ip addr add 172.16.0.1/24 dev tap$1; }
silence_tap() { ip link set tap$1 down; }
request() { printf '%s %s HTTP/1.1\r\nContent-Length: %s\r\n\r\n%s' "$2" "$3" "${#4}" "${4:-}" | { cat; usleep ${patience:-40000}; } | timeout 20 nc local:$1.sock | tr -d '\r'; echo; }
S
    cat tests/snapshot-steps.sh; } > "$work/script"
  L1_MIB=5120 tools/nested/run.sh "$work/script" 300 $high guest/test-initrd="$work/initrd" guest/vm1.json="$work/vm1.json" guest/vm2.json="$work/vm2.json" \
    guest/disk.img="$work/disk.img" guest/pmem.img="$work/pmem.img" guest/tun.ko="$work/tun.ko" guest/uffd="$work/uffd" bin/vsock=.build/vsock-guest > "$work/out"
else
  for n in 1 2; do config $n "$PWD/.assets/guest/vmlinux-6.1.188" "$work/initrd" .; done
  { cat <<S
cd "$work"; BLOODVM="$PWD/.build/bloodvm" VSOCK="$PWD/.build/vsock-host"
S
    cat <<'S'
use_tap() { :; }; silence_tap() { :; }
request() { curl -s -i -m 20 --unix-socket $1.sock -X $2 "http://localhost$3" ${4:+-d "$4"} | tr -d '\r'; echo; }
S
    cat tests/snapshot-steps.sh; } > "$work/script"
  sh "$work/script" < /dev/null > "$work/out" 2>&1
fi
cat "$work/out"
grep -q '^finished' "$work/out" && ! grep -q 'not ok' "$work/out" && echo PASS || { echo FAIL; exit 1; }
