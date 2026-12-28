#!/bin/sh
# Asks the metadata service the same questions under BloodVM and Firecracker,
# through the API and from inside a guest, on Linux/KVM in a nested host. All
# answers must be equal.
set -eu
cd "$(dirname -- "$0")/.."
. tools/arch.sh
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
python3 -I tools/nested/mkcpio.py "$work/initrd" bin=@dir dev=@dir proc=@dir sys=@dir tmp=@dir \
  dev/console=@node:5:1 bin/busybox="$BUSYBOX" init=tests/guest/init extra.sh=tests/guest/mmds.sh
module drivers/net/tun "$work/tun.ko"
python3 -I - > "$work/metadata.json" <<'P'
import json
print(json.dumps({"name": {"second": "Doe", "first": "John"}, "age": 43, "list": ["a", {"b": 1.5}, 1e30, -0.0], "empty": {},
                  "on": True, "a/b": "slash", "deep": {"er": {"z": None, "a": [[]]}}, "unicode": "\u00e9\u2028\u0001\"\\", "big": "0123456789" * 4000}))
P
cat > "$work/script" <<'S'
[ ! -s /guest/tun.ko ] || insmod /guest/tun.ko; mkdir -p /dev/net; [ -e /dev/net/tun ] || mknod /dev/net/tun c 10 200
for n in 0 1; do tunctl -t tap$n >/dev/null; ip addr add 172.16.$n.1/24 dev tap$n; ip link set tap$n up; done
. /guest/api-client
args="console=ttyS0 reboot=k panic=1 i8042.dumbkbd quiet t.cpus=1"
start() { # VERSION MONITOR OPTIONS...
  dir=/tmp/$1-$2; mkdir $dir; cd $dir; sock=$dir/sock out=$dir/serial vmm=$2; shift 2
  $vmm --api-sock $sock --id my-vm --metrics-path metrics "$@" < /dev/null > stdout 2>&1 & pid=$!
  usleep 300000
}
boot() { # ADDRESS
  req PUT /machine-config '{"vcpu_count": 1, "mem_size_mib": 128}'
  req PUT /boot-source "{\"kernel_image_path\": \"/guest/Image\", \"initrd_path\": \"/guest/test-initrd\", \"boot_args\": \"$args t.mmds=$1\"}"
  req PUT /entropy '{}'
  req PUT /serial "{\"serial_out_path\": \"$out\"}"
  req PUT /actions '{"action_type": "InstanceStart"}'
  for _ in $(seq 300); do grep -q 'guest waiting' $out && break; usleep 100000; done
}
finish() { # NAME
  req PUT /actions '{"action_type": "FlushMetrics"}'
  for _ in $(seq 80); do kill -0 $pid 2>/dev/null || break; usleep 100000; done
  kill $pid 2>/dev/null; wait $pid; echo "exit status $?"
}
nics() {
  req PUT /network-interfaces/eth0 '{"iface_id": "eth0", "host_dev_name": "tap0", "guest_mac": "06:00:ac:10:00:02"}'
  req PUT /network-interfaces/eth1 '{"iface_id": "eth1", "host_dev_name": "tap1", "guest_mac": "06:00:ac:10:01:02"}'
}
v1() {
  req GET /mmds
  req PATCH /mmds '{"a": 1}'
  req PUT /mmds 'nope'
  req PUT /mmds '{"a": x}'
  req PUT /mmds "\"$(head -c 41000 /dev/zero | tr '\0' a)\"" | cut -c 1-200
  req PUT /mmds/config '{"network_interfaces": ["eth0"]}'
  nics
  req PUT /mmds/config '{"network_interfaces": []}'
  req PUT /mmds/config '{"network_interfaces": ["eth0", "eth9"]}'
  req PUT /mmds/config '{"network_interfaces": ["eth0"], "ipv4_address": "169.254.0.1"}'
  req PUT /mmds/config '{"network_interfaces": ["eth1", "eth0"]}'
  req GET /vm/config
  # Replacing an interface takes the service off it.
  req PUT /network-interfaces/eth0 '{"iface_id": "eth0", "host_dev_name": "tap0"}'
  req GET /vm/config
  req PUT /network-interfaces/eth1 '{"iface_id": "eth1", "host_dev_name": "tap1"}'
  req GET /vm/config
  req PUT /mmds/config '{"network_interfaces": ["eth0"]}'
  req PUT /mmds '{"gone": 1}'
  req PATCH /mmds '{"b": {"c": 2}, "gone": null}'
  req GET /mmds
  req PUT /mmds "$(cat /guest/metadata.json)" | cut -c 1-200
  boot 169.254.169.254
  req GET /mmds | cut -c 1-200
  req PUT /mmds/config '{"network_interfaces": ["eth0"]}'
  req PATCH /mmds "{\"more\": \"$(head -c 41000 /dev/zero | tr '\0' a)\"}" | cut -c 1-200
  # 20 kB/s, so that the guest can cut the line during a transfer.
  req PATCH /network-interfaces/eth0 '{"iface_id": "eth0", "rx_rate_limiter": {"bandwidth": {"size": 5000, "refill_time": 250}}}'
  req PATCH /mmds '{"list": null, "name": {"first": null, "third": "x"}, "changed": "yes"}'
  req GET /mmds | sed 's/0123456789//g'
  finish
}
v2() {
  req GET /mmds | cut -c 1-200
  nics
  req PUT /mmds/config '{"version": "V2", "network_interfaces": ["eth0"], "ipv4_address": "169.254.170.2", "imds_compat": true, "disable_host_get": true}'
  req GET /mmds
  boot 169.254.170.2
  req GET /mmds
  req PATCH /mmds '{"big": null}'
  req PUT /mmds '{"changed": "yes", "name": {"x": {}}}'
  finish
}
none() {
  req PUT /mmds '{"a": 1}'
  # Firecracker shows several running devices in random order, so here is one.
  req PUT /network-interfaces/eth0 '{"iface_id": "eth0", "host_dev_name": "tap0"}'
  boot ''
  req GET /mmds
  req PUT /mmds '{"a": 1}'
  req PATCH /mmds '{"a": 1}'
  req GET /vm/config
  kill $pid; wait $pid 2>/dev/null
}
for round in v1 v2 none; do
  for vmm in firecracker bloodvm; do
    case $round in v2) start $round $vmm --metadata /guest/metadata.json ;; *) start $round $vmm --mmds-size-limit 41000 ;; esac
    $round > api 2>&1
    tr -d '\r' < serial | grep -v '^mmds-time\|^\[' > guest
    sed "s/^/$round $vmm metrics| /" metrics
    tr -d '\r' < serial | grep '^mmds-time' | sed "s/^/$round $vmm /"
    grep -aE 'forbidden|crash' stdout
  done
  for f in api guest; do
    sed -i "s|/tmp/$round-[a-z]*||g" /tmp/$round-*/$f
    grep -hE '^(ok|not ok) |^exit status' /tmp/$round-bloodvm/$f | sed "s/^/$round /"
    echo "$round $f $(grep -c '^>>>' /tmp/$round-bloodvm/$f) requests"
    diff -U 8 /tmp/$round-firecracker/$f /tmp/$round-bloodvm/$f && echo "$round $f same"
  done
done
echo finished
S
tools/nested/run.sh "$work/script" 110 guest/test-initrd="$work/initrd" guest/tun.ko="$work/tun.ko" guest/metadata.json="$work/metadata.json" \
  guest/api-client=tests/guest/api-client > "$work/out"
[ $# = 0 ] || cp "$work/out" "$1"
python3 -I tests/mmds.py "$work/out"
