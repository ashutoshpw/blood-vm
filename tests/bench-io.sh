#!/bin/sh
# Compares device I/O under BloodVM and under Firecracker on nested Linux/KVM.
# Both get the same kernel, disk image, two vCPUs, memory and default security
# filters. A round boots each once, and rounds alternate which goes first.
#
# Usage: tests/bench-io.sh [ROUNDS] [NAME ...]
#
# With NAMEs, only what starts with one of them is measured: disk, net-send...
#
# Prints one number per round and monitor: the median and the 95th percentile of
# single operations within the round, or a rate. Then the median and the bad 5%
# of those. Disk requests are O_DIRECT in the guest and always hit the host's
# page cache. OTHER=path compares another BloodVM build instead of
# Firecracker.
set -eu
cd "$(dirname -- "$0")/.."
. tools/arch.sh
rounds=${1:-5}; [ $# -eq 0 ] || shift
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
tools/cross/clang --target=$ARCH-linux-musl -static -O2 -s tests/guest/io.c -o "$work/io"
cat > "$work/init" <<'S'
#!/bin/busybox sh
/bin/busybox --install -s /bin
export PATH=/bin
mount -t devtmpfs dev /dev; mount -t proc proc /proc; mount -t sysfs sys /sys
ip addr add 172.16.0.2/24 dev eth0; ip link set eth0 up
io guest $(tr ' ' '\n' < /proc/cmdline | sed -n 's/^t.only=//p' | tr , ' ') 2>&1
reboot -f
S
python3 -I tools/nested/mkcpio.py "$work/initrd" bin=@dir dev=@dir proc=@dir sys=@dir \
  dev/console=@node:5:1 bin/busybox="$BUSYBOX" init="$work/init" bin/io="$work/io"
module drivers/net/tun "$work/tun.ko"
cat > "$work/vm.json" <<J
{"boot-source": {"kernel_image_path": "/guest/Image", "initrd_path": "/guest/io-initrd",
  "boot_args": "console=ttyS0 reboot=k panic=1 quiet t.only=$(echo "$*" | tr ' ' ,)"},
 "machine-config": {"vcpu_count": 2, "mem_size_mib": 256},
 "drives": [{"drive_id": "data", "is_root_device": false, "is_read_only": false, "path_on_host": "/tmp/disk"}],
 "network-interfaces": [{"iface_id": "eth0", "host_dev_name": "tap0", "guest_mac": "06:00:ac:10:00:02"}],
 "vsock": {"guest_cid": 3, "uds_path": "/tmp/v.sock"}}
J
echo "rounds=$rounds other=${OTHER:+other}" > "$work/script"
cat >> "$work/script" <<'S'
[ ! -s /guest/tun.ko ] || insmod /guest/tun.ko
ls /dev/net/tun > /dev/null || { mkdir -p /dev/net; mknod /dev/net/tun c 10 200; }
dd if=/dev/urandom of=/tmp/disk bs=1M count=128 2> /dev/null
io host /tmp/v.sock &
run() {
  rm -f /tmp/v.sock
  # A used tap remembers the last guest as unreachable and may drop everything.
  tunctl -d tap0 > /dev/null 2>&1 || true
  tunctl -t tap0 > /dev/null; ip addr add 172.16.0.1/24 dev tap0; ip link set tap0 up
  timeout 30 $1 --no-api --config-file /guest/vm.json < /dev/null 2>&1 | tr -d '\r' | grep -aE '^io |rror|anic|^[a-z ]+: ' | sed "s/^/[$2 $1] /"
}
for n in $(seq "$rounds"); do
  if [ $((n % 2)) = 1 ]; then order="bloodvm ${other:-firecracker}"; else order="${other:-firecracker} bloodvm"; fi
  for monitor in $order; do run "$monitor" "$n"; done
done
S
tools/nested/run.sh "$work/script" $((20 + rounds * 20)) bin/io="$work/io" guest/tun.ko="$work/tun.ko" guest/vm.json="$work/vm.json" \
  guest/io-initrd="$work/initrd" ${OTHER:+bin/other="$OTHER"} > "$work/out" 2>&1
[ -z "${VERBOSE:-}" ] || cat "$work/out"
python3 -I - "$work/out" "$rounds" <<'P'
import math, re, sys
runs, units, order, extra = {}, {}, [], []
for line in open(sys.argv[1], errors="replace"):
    m = re.match(r"\[\d+ (\w+)\] io (\S+) (\S+) ([\d.]+)(?: ([\d.]+))?$", line.strip())
    if not m:
        if line.startswith("["): extra.append(line.rstrip())
        continue
    monitor, name, unit, value, p95 = m.groups()
    for key, v in ((name, value), (name + " p95", p95)):
        if v is None: continue
        if key not in order: order.append(key)
        units[key] = unit
        runs.setdefault((key, monitor), []).append(float(v))
def pick(values, share):
    return sorted(values)[math.ceil(share * len(values)) - 1]
other = "other" if any(m == "other" for _, m in runs) else "firecracker"
bad = not order
table = []
for key in order:
    print(f"{key} ({units[key]})")
    mid = {}
    for monitor in ("bloodvm", other):
        got = runs.get((key, monitor), [])
        bad |= len(got) != int(sys.argv[2])
        if not got: continue
        mid[monitor] = pick(got, 0.5)
        # The bad end: high for a time, low for a rate.
        tail = ("p95", 0.95) if units[key] == "us" else ("p5", 0.05)
        print(f"  {monitor:12} median {mid[monitor]:<9g} {tail[0]:3} {pick(got, tail[1]):<9g} runs", *(f"{v:g}" for v in got))
    if len(mid) == 2:
        over, under = (other, "bloodvm") if units[key] == "us" else ("bloodvm", other)
        # A load that stays in the guest can be too short for its clock.
        gain = f"{mid[over] / mid[under]:.2f}x as fast" if mid[under] else ""
        table.append(f"{key:26} {units[key]:9} {mid['bloodvm']:>9g} {mid[other]:>12g}  {gain}")
print(*sorted(set(extra)), sep="\n")
print(f"\n{'median of medians':26} {'':9} {'bloodvm':>9} {other:>12}", *table, sep="\n")
print("INCOMPLETE" if bad else "complete")
sys.exit(bad)
P
