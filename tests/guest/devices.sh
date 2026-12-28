# Watches the host resize this guest's memory, then measures its network; init
# runs this as /extra.sh. See tests/guest/api-devices for the host's side.
total() { sed -n 's/MemTotal: *\([0-9]*\).*/\1/p' /proc/meminfo; }
# until_total OPERATOR KIB: waits until the comparison holds.
until_total() { for _ in $(seq 300); do [ "$(total)" "$1" "$2" ] && return; usleep 50000; done; false; }
ip addr add 172.16.0.2/24 dev eth0; ip link set eth0 up
echo online_movable > /sys/devices/system/memory/auto_online_blocks
at_start=$(total)
echo "guest waiting"
check balloon-grew until_total -le $((at_start - 60000))
check balloon-shrank until_total -ge "$at_start"
check memory-plugged until_total -ge $((at_start + 250000))
check memory-unplugged until_total -le "$at_start"
now() { cut -d' ' -f1 /proc/uptime; }
# 400 kB at 200 kB/s, of which the first 100 kB are free.
a=$(now); dd if=/dev/zero bs=1000 count=400 2>/dev/null | nc 172.16.0.1 5001
while grep -q ':1389 0[^56]' /proc/net/tcp; do usleep 5000; done
check net-limited awk "BEGIN{d = $(now) - $a; exit !(d > 1.0 && d < 3)}"
# The host still has a request to send.
sleep 1
