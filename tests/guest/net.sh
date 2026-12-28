# Extra checks for a guest with a network interface; init runs this as
# /extra.sh. The host at t.peer sends and expects `seq 1 300000`, 2 MB.
peer=$(arg t.peer)
now() { cut -d' ' -f1 /proc/uptime; }
# Checks that COMMAND takes at least LEAST seconds, as the limits in
# net_config.py demand: timed NAME LEAST COMMAND...
timed() {
  name=$1 least=$2; shift 2
  a=$(now); "$@"; b=$(now)
  echo "net-time $name $(awk "BEGIN{print $b-$a}") s"
  [ -z "$(arg t.limited)" ] || check "$name-limited" awk "BEGIN{exit !($b-$a >= $least)}"
}
# Lasts until the host has acknowledged everything: any socket to port 5001
# (0x1389) that is left is in FIN_WAIT2 or TIME_WAIT.
upload() { nc "$peer" 5001 < /blob; while grep -q ':1389 0[^56]' /proc/net/tcp; do usleep 5000; done; }
download() { nc "$peer" 5002 < /dev/null > /down; }

check net-mac test "$(cat /sys/class/net/eth0/address)" = "$(arg t.mac)"
check net-mtu test "$(cat /sys/class/net/eth0/mtu)" = "$(arg t.mtu)"
echo "net-features $(cat /sys/class/net/eth0/device/features)"
ip addr add "$(arg t.ip)/24" dev eth0; ip link set eth0 up
check net-ping ping -c 5 -i 0.1 -W 2 "$peer"
seq 1 300000 > /blob
timed upload 1.2 upload
timed download 1.2 download
check net-download cmp /blob /down
if [ -n "$(arg t.limited)" ]; then
  check root-args grep -q ' root=PARTUUID=b100d001-01 ro' /proc/cmdline
  # What follows the two dashes is init's.
  check init-args sh -c "tr '\\0' ' ' < /proc/1/cmdline | grep -q '/init for-init $'"
  check root-first test -d /sys/block/vda/vda1
  timed disk 1.5 dd if=/dev/vda of=/dev/null bs=64k count=32 2>/dev/null
  timed rng 0.3 dd if=/dev/hwrng of=/dev/null bs=1k count=64 2>/dev/null
fi
bulk=$(arg t.bulk)
if [ -n "$bulk" ]; then
  # nc copies 1 KiB at a time; dd writes straight to the socket.
  a=$(now); nc "$peer" 5003 -e dd if=/dev/zero bs=64k count=$((bulk * 16)) 2>/dev/null
  b=$(now); got=$(nc "$peer" 5004 < /dev/null | wc -c); c=$(now)
  echo "net-bulk $bulk MiB up $(awk "BEGIN{print $b-$a}") s, $((got >> 20)) MiB down $(awk "BEGIN{print $c-$b}") s"
fi
nc -l -p 5005 < /dev/null > /in
check net-inbound cmp /blob /in
