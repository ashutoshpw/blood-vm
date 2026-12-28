#!/bin/sh
# Checks the jailer on Linux/KVM inside a nested host: it must leave the same
# jail and the same process as Firecracker's, and boot a guest without root.
# Needs PROGRAMS="bloodvm jailer" tools/build-linux.sh $ARCH.
set -eu
cd "$(dirname -- "$0")/.."
. tools/arch.sh
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
python3 -I tools/nested/mkcpio.py "$work/initrd" bin=@dir dev=@dir proc=@dir sys=@dir tmp=@dir \
  dev/console=@node:5:1 bin/busybox="$BUSYBOX" init=tests/guest/init
python3 -I tests/config.py "$work" /guest/Image /guest/test-initrd 2 /guest > "$work/vm.json"
python3 -I tests/tiny_kernel.py "$work/loop" $ARCH forever

# Runs in the jail in place of a monitor and describes what it got.
cat > "$work/show" <<'S'
#!/sh
PATH=/
# /proc is the host's, so $$ means something else there in a PID namespace.
read -r me rest < /proc/self/stat
echo "arguments $(echo "$@" | sed 's/-us [0-9]*/-us N/g')"
echo "environment $(tr '\0' ' ' < /proc/$me/environ)"
grep -E '^(Uid|Gid|Groups|CapEff|CapPrm):' /proc/self/status
# Without a pipe, whose own descriptors may or may not be gone yet.
ls /proc/$me/fd > /host-fds
echo "descriptors $(tr '\n' ' ' < /host-fds)"
echo "streams $(readlink /proc/$me/fd/0) $(readlink /proc/$me/fd/2)"
exec >> /out 2>&1  # For a daemon, whose own output is lost.
grep -E 'open files|file size' /proc/self/limits
echo "cgroup $(cat /proc/self/cgroup | tr '\n' ' ')"
echo "directory $(pwd)"
echo "innermost pid $(grep NSpid /proc/$me/status | wc -w)"
echo "session leader $([ "$(cut -d' ' -f6 /proc/$me/stat)" = "$me" ] && echo yes || echo no)"
echo "own network $([ "$(readlink /proc/self/ns/net)" = "$(cat /host-net)" ] && echo no || echo yes)"
echo "own mounts $([ "$(readlink /proc/self/ns/mnt)" = "$(cat /host-mnt)" ] && echo no || echo yes)"
echo "mounts $(cut -d' ' -f5 /proc/self/mountinfo | tr '\n' ' ')"
S

cat > "$work/script" <<'S'
# pivot_root doesn't work on the initial file system, so move to another one.
mount -t tmpfs -o size=1200m root /tmp
cp -a /bin /guest /tmp/; mkdir /tmp/dev /tmp/proc /tmp/sys /tmp/tmp
for d in dev proc sys; do mount --move /$d /tmp/$d; done
cp /inside.sh /tmp/; cd /tmp; mount --move . /
exec chroot . /bin/sh /inside.sh
S
cat > "$work/inside.sh" <<'S'
expect() { name=$1; shift; if "$@"; then echo "ok $name"; else echo "not ok $name"; fi; }
mkdir -p /srv/jailer /cg1 /cg2
mount -t cgroup -o net_cls cg /cg1; mount -t cgroup2 cg2 /cg2
mkdir /cg2/plain
# A network namespace with a name.
touch /tmp/netns; unshare -n sh -c 'sleep 60' & sleep 1
mount --bind /proc/$!/ns/net /tmp/netns

# describe JAILER ID FLAGS...: the jailed process, then the jail it left.
describe() {
  program=$1; id=$2; shift 2
  jail=/srv/jailer/show/$id/root
  mkdir -p $jail/proc; cp /bin/busybox $jail/sh; mount -t proc proc $jail/proc
  for f in ls grep sed tr cat cut wc pwd readlink; do ln -s /sh $jail/$f; done
  readlink /proc/self/ns/net > $jail/host-net; readlink /proc/self/ns/mnt > $jail/host-mnt
  : > $jail/out; : > $jail/host-fds; chmod 666 $jail/out $jail/host-fds
  SECRET=1 $program --id $id --exec-file /guest/show --uid 123 --gid 456 "$@" -- --extra "two words" 7< /etc-file > $jail/out 2>&1
  echo "exit $?"; sleep 1
  sed -e 's/^jailer: //' -e '/^Error: /d' $jail/out
  umount $jail/proc
  (cd $jail; find . -not -name proc -not -name host-\* | sort | xargs stat -c '%n %F %a %u:%g %t:%T')
  find $jail/sys -type f 2> /dev/null | sort | xargs cat 2> /dev/null
  [ -s $jail/show.pid ] && echo "pid recorded"
}
echo x > /etc-file; chmod 755 /guest/show
same() {
  name=$1; id=$2; shift 2
  describe jailer $id "$@" > /tmp/ours; rm -rf /srv/jailer/show; rmdir /cg*/show/* 2> /dev/null
  describe fc-jailer $id "$@" > /tmp/theirs; rm -rf /srv/jailer/show; rmdir /cg*/show/* 2> /dev/null
  expect "same-as-firecracker-$name" cmp /tmp/ours /tmp/theirs
  cmp -s /tmp/ours /tmp/theirs || diff /tmp/theirs /tmp/ours
}
same plain a
expect environment-empty grep -q '^environment $' /tmp/ours
expect descriptors-closed sh -c "grep '^descriptors' /tmp/ours | grep -vq ' 7 '"
same limits b --resource-limit fsize=4096000 --resource-limit no-file=100
expect limits-set grep -q '4096000' /tmp/ours
same pid-namespace c --new-pid-ns
expect is-process-1 grep -q 'innermost pid 3' /tmp/ours
same network d --netns /tmp/netns
expect network-joined grep -q 'own network yes' /tmp/ours
same daemon e --daemonize
same daemon-in-pid-namespace f --daemonize --new-pid-ns
same cgroup-v1 k --cgroup net_cls.classid=7
expect cgroup-v1-entered grep -q 'net_cls:/show/k' /tmp/ours
same cgroup-v2 g --cgroup-version 2 --cgroup pids.max=9
expect cgroup-v2-entered grep -q '0::/show/g' /tmp/ours
same cgroup-v2-existing h --cgroup-version 2 --parent-cgroup plain
expect cgroup-v2-existing-entered grep -q '0::/plain' /tmp/ours
same cgroup-missing i --cgroup cpu.shares=10
same bad-cgroup j --cgroup pids.max

# A guest without root. Everything the monitor opens lies in the jail.
prepare() {
  jail=/srv/jailer/bloodvm/$1/root
  mkdir -p $jail/guest; cp /guest/Image /guest/test-initrd /guest/vm.json /guest/disk.img /guest/pmem.img $jail/guest/; chown -R 123:456 $jail/guest
}
finished() { grep -q 'guest done' $1 && ! grep -q 'not ok' $1; }
prepare vm-1
jailer --id vm-1 --exec-file /bin/bloodvm --uid 123 --gid 456 --new-pid-ns --netns /tmp/netns --cgroup-version 2 --cgroup pids.max=20 \
  --resource-limit no-file=64 -- --no-api --config-file /guest/vm.json < /dev/null > /tmp/log 2>&1
for _ in $(seq 400); do [ -s $jail/bloodvm.pid ] && break; usleep 5000; done
pid=$(cat $jail/bloodvm.pid)
# Holds the monitor still as soon as its filter is on: the guest may finish quickly.
for _ in $(seq 400); do grep -q '^Seccomp:.2' /proc/$pid/status && break; usleep 5000; done
kill -STOP $pid
grep -E '^(Uid|Gid|NSpid|Seccomp|NoNewPrivs|CapEff):' /proc/$pid/status
expect monitor-unprivileged sh -c "grep -q '^Uid:.123.123.123.123' /proc/$pid/status && grep -q '^CapEff:.0*$' /proc/$pid/status"
expect monitor-filtered grep -q '^Seccomp:.2' /proc/$pid/status
expect monitor-in-cgroup grep -q '0::/bloodvm/vm-1' /proc/$pid/cgroup
expect monitor-root test "$(ls /proc/$pid/root/ | tr '\n' ' ')" = "bloodvm bloodvm.pid dev guest run $([ $(uname -m) = x86_64 ] || echo "sys ")"
kill -CONT $pid
sleep 7
expect jailed-guest-passes finished /tmp/log
finished /tmp/log || tail -20 /tmp/log
rm $jail/guest/Image

prepare vm-2
timeout 12 jailer --id vm-2 --exec-file /bin/bloodvm --uid 123 --gid 456 -- --no-api --config-file /guest/vm.json --metrics-path /guest/metrics < /dev/null > /tmp/log 2>&1
expect jailed-guest-exit test $? = 0
# From the jailer's start to the monitor's, which takes far less than a second.
expect startup-timed grep -qE '"process_startup_time_us":[1-9][0-9]{0,5},' $jail/guest/metrics
expect jailed-guest-in-foreground finished /tmp/log
jailer --id vm-2 --exec-file /bin/bloodvm --uid 123 --gid 456 > /tmp/log 2>&1
expect used-jail-refused test $? = 1
jailer --id ../x --exec-file /bin/bloodvm --uid 123 --gid 456 > /tmp/log 2>&1
expect bad-id-refused grep -q 'Invalid instance ID' /tmp/log

# A working set made outside a jail serves inside, where none can be made.
# request SOCKET METHOD PATH BODY
request() { { printf '%s %s HTTP/1.1\r\nContent-Length: %d\r\n\r\n%s' "$2" "$3" ${#4} "$4"; usleep 100000; } | timeout 5 nc local:$1 > /tmp/answer; }
answered() { grep -q "$1" /tmp/answer || { cat /tmp/answer /tmp/log | head -c 2000; false; }; }
until_ready() { for _ in $(seq 400); do [ -S $1 ] && break; usleep 5000; done; }
load='"snapshot_path": "guest/state", "mem_backend": {"backend_path": "guest/memory", "backend_type": "File"}, "resume_vm": true'
if [ $(uname -m) = aarch64 ]; then
  jail=/srv/jailer/bloodvm/vm-3/root; mkdir -p $jail/guest; cd $jail
  echo '{"boot-source": {"kernel_image_path": "/guest/loop"}, "drives": [], "machine-config": {"vcpu_count": 1, "mem_size_mib": 128}}' > /tmp/loop.json
  bloodvm --api-sock /tmp/1.sock --config-file /tmp/loop.json < /dev/null > /dev/null 2>&1 & pid=$!
  until_ready /tmp/1.sock; usleep 200000
  request /tmp/1.sock PATCH /vm '{"state": "Paused"}'
  request /tmp/1.sock PUT /snapshot/create '{"snapshot_path": "guest/state", "mem_file_path": "guest/memory"}'
  kill $pid
  bloodvm --api-sock /tmp/2.sock < /dev/null > /dev/null 2>&1 & pid=$!
  until_ready /tmp/2.sock
  request /tmp/2.sock PUT /snapshot/load "{$load}"
  request /tmp/2.sock PUT /snapshot/working-set '{"path": "guest/list"}'
  expect list-made-outside answered ' 204 '
  kill $pid
  chown -R 123:456 guest; cd /
  jailer --id vm-3 --exec-file /bin/bloodvm --uid 123 --gid 456 -- --api-sock /guest/sock < /dev/null > /tmp/log 2>&1 & pid=$!
  until_ready $jail/guest/sock
  request $jail/guest/sock PUT /snapshot/load "{$load, \"working_set_path\": \"guest/list\"}"
  expect jailed-load-with-list answered ' 204 '
  usleep 200000
  expect jailed-list-used sh -c '! grep -a "ignoring the working set" /tmp/log'
  expect jailed-clone-runs test $(wc -c < /tmp/log) -gt 100
  request $jail/guest/sock PUT /snapshot/working-set '{"path": "guest/other"}'
  expect jailed-list-refused answered 'Working set error: Cannot read /proc/self/pagemap: No such file'
  kill $pid
fi
echo finished
poweroff -f
S
L1_MIB=2048 tools/nested/run.sh "$work/script" 90 inside.sh="$work/inside.sh" guest/show="$work/show" bin/jailer=.build/jailer-$ARCH \
  bin/fc-jailer="$FIRECRACKER/jailer-v1.19.0-$ARCH" guest/test-initrd="$work/initrd" guest/vm.json="$work/vm.json" \
  guest/disk.img="$work/disk.img" guest/pmem.img="$work/pmem.img" guest/loop="$work/loop" > "$work/out"
cat "$work/out"
grep -q '^finished' "$work/out" && ! grep -q '^not ok' "$work/out" && echo PASS || { echo FAIL; exit 1; }
