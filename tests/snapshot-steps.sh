# The snapshot checks, for tests/snapshot.sh on a Mac and in the nested host.
# Needs: BLOODVM and VSOCK, the programs; `request SOCKET METHOD PATH [BODY]`,
# which prints the answer with its headers; `use_tap N` and `silence_tap N`; and
# in the current directory vm1.json, vm2.json and what they name.

fail() { echo "not ok $1"; shift; for f; do echo "== $f"; tail -n 40 "$f"; done; }
check() { name=$1; shift; if "$@" > check.out 2>&1; then echo "ok $name"; else fail "$name" check.out $logs; fi; }
wait_for() { n=0; until grep -aq "$1" "$2"; do sleep 0.1; n=$((n + 1)); [ $n -lt 250 ] || return 1; done; }
# is STATUS SOCKET METHOD PATH [BODY]
is() { want=$1; shift; request "$@" > answer; cat answer; grep -q "^HTTP/1.1 $want" answer; }
# run NAME [ARGUMENTS]: starts a monitor with the socket NAME.sock. The guest
# writes to NAME.log, the monitor to NAME.vmm.
run() {
  name=$1; shift; rm -f $name.sock
  "$BLOODVM" --api-sock $name.sock --log-path $name.vmm "$@" < /dev/null > $name.log 2> $name.err &
  eval "pid_$name=$!"; logs="$name.log $name.err $name.vmm"
  n=0; until [ -S $name.sock ]; do sleep 0.02; n=$((n + 1)); [ $n -lt 250 ] || return 1; done
  # A snapshot has the metadata service, but not its contents.
  request $name PUT /mmds "{\"name\": \"$name\"}" > /dev/null
}
# Presses the button once the guest waits for it; the monitor must then end well.
finish() {
  eval "pid=\$pid_$1"; logs="$1.log $1.err $1.vmm"
  check "$1-guest-got-far" wait_for 'guest waits for the button' $1.log
  check "$1-button" is 204 $1 PUT /actions '{"action_type": "SendCtrlAltDel"}'
  ( sleep 20; kill -9 $pid ) > /dev/null 2>&1 & timer=$!
  code=0; wait $pid || code=$?
  kill $timer 2> /dev/null; wait $timer 2> /dev/null
  check "$1-exit" test $code = 0
  check "$1-guest-content" sh -c "tr -d '\r' < $1.log | grep -a 'not ok' && exit 1; [ $1 = original$cpus ] || [ $1 = late ] || ! grep -a time-jump $1.log || exit 1; grep -aq 'guest done' $1.log"
}
# The last number CPU $2 had printed whole in the first $3 bytes of log $1.
count_at() { head -c "$3" $1.log | tr -d '\r' | awk -v cpu="$2" '{ line = last; last = $0; split(line, f, " "); if (f[1] == "count" && f[2] == cpu) at = f[3] } END { print at + 0 }'; }
# Log $1 goes on from the first $3 bytes of log $2 on every CPU, without a gap.
goes_on() {
  for cpu in $(seq 0 $((cpus - 1))); do
    tr -d '\r' < $1.log | awk -v cpu=$cpu -v from="$(count_at $2 $cpu $3)" '
      $1 == "count" && $2 == cpu && NF == 3 { if (!first) first = $3; else if ($3 != last + 1) bad = 1; last = $3 }
      # Two numbers after `from` may have been on their way out already.
      END { print "cpu " cpu " at " from ", restored " first ".." last; exit !(from > 1 && first > from && first <= from + 2 && last == 170 && !bad) }' || return 1
  done
}
pause() { check "$1-pause" is 204 $1 PATCH /vm '{"state": "Paused"}'; sleep 0.1; bytes=$(($(wc -c < $1.log))); }
resume() { check "$1-resume" is 204 $1 PATCH /vm '{"state": "Resumed"}'; }
# create SOCKET TYPE STATE
create() { check "$1-create-$2" is 204 $1 PUT /snapshot/create "{\"snapshot_type\": \"$2\", \"snapshot_path\": \"$3\", \"mem_file_path\": \"memory\"}"; }
# load SOCKET STATE RESUME [MORE]
load() { is 204 $1 PUT /snapshot/load "{\"snapshot_path\": \"$2\", \"mem_backend\": {\"backend_path\": \"memory\", \"backend_type\": \"File\"}, \"resume_vm\": $3, \"track_dirty_pages\": $track${4:-}}"; }
# uffd NAME STATE: the memory comes from another process, page by page.
uffd() {
  rm -f v.sock uffd.sock; $UFFD uffd.sock memory & handler=$!
  until [ -S uffd.sock ]; do sleep 0.02; done
  run $1
  check $1-load is 204 $1 PUT /snapshot/load "{\"snapshot_path\": \"$2\", \"mem_backend\": {\"backend_path\": \"uffd.sock\", \"backend_type\": \"Uffd\"}, \"resume_vm\": true}"
  check $1-has-no-list refused "Working set error: the microVM's memory doesn't come from a file" $1 PUT /snapshot/working-set '{"path": "list.uffd"}'
  finish $1
  kill $handler 2> /dev/null || true
}
answers() { want=$1; shift; request "$@" > answer; cat answer; grep -q "$want" answer; }
refused() { why=$1; shift; is 400 "$@" && grep -qF "$why" answer; }

kib() { du -k $1 | cut -f1; }
# At most $1 pages differ between two files of memory.
alike() { cmp -l $2 $3 | awk -v most=$1 '{ page = int(($1 - 1) / 4096); if (page != last || !n) { n++; if (n < 9) print "page " page }; last = page } END { print n + 0 " pages differ"; exit !(n <= most) }'; }

le32() { printf "\\$(printf %03o $(($1 & 255)))\\$(printf %03o $(($1 >> 8 & 255)))\\$(printf %03o $(($1 >> 16 & 255)))\\$(printf %03o $(($1 >> 24 & 255)))"; }
# A working set that says the guest wrote to all of a memory of $1 pages.
all_written() { printf 'BLOODWS\0'; le32 1; le32 $1; le32 0; le32 1; le32 0; le32 0; le32 $1; }

$VSOCK serve ./v.sock_52 & echo1=$!
$VSOCK serve ./w.sock_52 & echo2=$!
until [ -S v.sock_52 ] && [ -S w.sock_52 ]; do sleep 0.02; done
for cpus in 1 2; do
  track=$([ $cpus = 1 ] && echo false || echo true)
  a=original$cpus b=copy$cpus c=diff$cpus d=again$cpus
  rm -f v.sock w.sock memory state*
  use_tap 0
  run $a --config-file vm$cpus.json
  $VSOCK call ./v.sock 1000000 8 70 & call=$!
  check $a-waits wait_for 'guest waits for memory' $a.log
  wait $call
  check $a-create-running refused 'Create snapshot error: Cannot save the microVM state: Operation not allowed: snapshot requires a paused microVM' \
    $a PUT /snapshot/create '{"snapshot_path": "state1", "mem_file_path": "memory"}'
  check $a-has-no-list refused "Working set error: the microVM wasn't restored from a snapshot" $a PUT /snapshot/working-set '{"path": "list.good"}'
  check $a-hotplug is 204 $a PATCH /hotplug/memory '{"requested_size_mib": 200}'
  check $a-counts wait_for 'count 0 5' $a.log
  # Where changes are tracked, memory can be copied ahead, while the guest runs.
  first=Full
  if [ $track = true ] && [ -e /proc/self ]; then
    first=Diff
    check $a-prepare-nowhere refused 'Prepare snapshot error: Cannot perform open on the memory backing file' $a PUT /snapshot/prepare '{"mem_file_path": "no/memory"}'
    # It lasts longer than other requests, and hanging up would end it.
    patience=800000
    check $a-prepare is 204 $a PUT /snapshot/prepare '{"mem_file_path": "memory"}'
    patience=
    check $a-still-runs answers '"state":"Running"' $a GET /
  else
    check $a-prepare refused 'Prepare snapshot error: this needs a microVM on Linux with track_dirty_pages' $a PUT /snapshot/prepare '{"mem_file_path": "memory"}'
  fi
  pause $a; before=$bytes
  check $a-create-nowhere refused 'Create snapshot error: Cannot perform open on the snapshot backing file: No such file or directory (os error 2)' \
    $a PUT /snapshot/create '{"snapshot_path": "no/state", "mem_file_path": "memory"}'
  # A frame would change the paused guest's memory.
  silence_tap 0
  create $a $first state1
  # Over an old file it must clear what the guest's empty pages would leave.
  size=$(wc -c < memory); head -c $size /dev/urandom > full
  check $a-create-over is 204 $a PUT /snapshot/create '{"snapshot_path": "state0", "mem_file_path": "full"}'
  # Each snapshot tells the guest anew that vsock connections ended: some 20 bytes.
  # A page left as it was would differ in some 4000.
  check $a-same-memory test $(cmp -l memory full | wc -l) -le 32
  echo "$a: the file takes $(kib memory) of $((size / 1024)) KiB, the full one $(kib full)"
  # A `Diff` has zeroes for the free memory that the guest gave back since the copy.
  check $a-sparse test $(kib $([ $first = Full ] && echo memory || echo full)) -lt $((size / 2048))
  rm full
  # Without tracking, a `Diff` has every page in memory, also the zeroes: a hole
  # would mean that the page hasn't changed.
  if [ $cpus = 1 ]; then
    check $a-create-apart is 204 $a PUT /snapshot/create '{"snapshot_type": "Diff", "snapshot_path": "state0", "mem_file_path": "diff"}'
    check $a-diff-keeps-zeroes test $(kib diff) -gt $(kib memory)
    rm diff
  fi

  # Two copies of one VM: the second needs its own disk, network and socket.
  use_tap 1
  cp disk.img disk2.img; cp pmem.img pmem2.img
  run $b
  net=; ! grep -q tap0 vm$cpus.json || net=', "network_overrides": [{"iface_id": "eth0", "host_dev_name": "tap1"}]'
  check $b-load load $b state1 true ", \"vsock_override\": {\"uds_path\": \"./w.sock\"}, \"drive_overrides\": [{\"drive_id\": \"data\", \"path_on_host\": \"./disk2.img\"}], \"pmem_overrides\": [{\"id\": \"pmem\", \"path_on_host\": \"./pmem2.img\"}]$net"
  check $b-runs answers '"state":"Running"' $b GET /
  check $b-machine answers '"mem_backend":{"backend_path":"memory","backend_type":"File"}' $b GET /machine-config
  check $b-balloon answers '"actual_mib":32' $b GET /balloon/statistics
  check $b-plugged answers '"plugged_size_mib":200' $b GET /hotplug/memory
  finish $b
  check $b-goes-on goes_on $b $a $before
  ! grep -q tap0 vm$cpus.json || check $b-metadata grep -aq "metadata $b" $b.log
  check $b-knows grep -aq 'guest knows it was restored' $b.log

  use_tap 0
  resume $a; sleep 0.3
  if [ $first = Diff ]; then
    # A copy that fails, or that nobody waits for any more, hands back the
    # changes it took: the next `Diff` must have them.
    mkdir -p small; mount -t tmpfs -o size=20m none small
    patience=800000
    check $a-prepare-full-disk refused 'Prepare snapshot error: Cannot perform flush on the memory backing file: No space left on device' $a PUT /snapshot/prepare '{"mem_file_path": "small/memory"}'
    patience=
    umount small
    body='{"mem_file_path": "dropped"}'
    { printf 'PUT /snapshot/prepare HTTP/1.1\r\nContent-Length: %s\r\n\r\n%s' ${#body} "$body"; usleep 3000; } | timeout 20 nc local:$a.sock > /dev/null || true
    check $a-hangup wait_for 'Gave up preparing a snapshot: .*the client hung up' $a.vmm
    check $a-survives-hangup answers '"state":"Running"' $a GET /
    rm -f dropped
    # A frame between two snapshots would make them differ.
    silence_tap 0
  fi
  pause $a; before=$bytes
  # This brings the memory file up to date with the second state.
  create $a Diff state2
  if [ $first = Diff ]; then
    check $a-create-whole is 204 $a PUT /snapshot/create '{"snapshot_path": "state0", "mem_file_path": "full"}'
    check $a-diff-misses-nothing alike 2 memory full
    rm full; use_tap 0
  fi
  resume $a
  finish $a
  check $a-unaware sh -c "! grep -aq 'guest knows' $a.log"

  # Loaded without resuming, then stopped again for a third snapshot.
  rm -f v.sock; run $c
  check $c-load load $c state2 false
  check $c-paused answers '"state":"Paused"' $c GET /
  sleep 1
  check $c-silent test ! -s $c.log
  resume $c
  for cpu in $(seq 0 $((cpus - 1))); do check $c-cpu$cpu-counts wait_for "count $cpu " $c.log; done
  sleep 0.2; pause $c; second=$bytes
  # Either way it writes to the file it runs from.
  create $c $([ $cpus = 1 ] && echo Full || echo Diff) state3
  resume $c
  finish $c
  check $c-goes-on goes_on $c $a $before

  rm -f v.sock; run $d
  check $d-load load $d state3 true
  if [ -e /proc/self/pagemap ]; then
    check $d-count wait_for 'count 0 ' $d.log
    check $d-list is 204 $d PUT /snapshot/working-set '{"path": "list.good"}'
  else
    check $d-list refused 'Working set error: Cannot read /proc/self/pagemap' $d PUT /snapshot/working-set '{"path": "list.good"}'
    all_written 1 > list.good
  fi
  finish $d
  check $d-goes-on goes_on $d $c $second

  # A snapshot of a clone leaves the holes in the file it runs from, even if
  # nothing is restored as huge pages. Restoring changes a few pages of devices.
  e=aside$cpus before=$(kib memory); rm -f v.sock; run $e
  check $e-load load $e state3 false "$([ $cpus = 2 ] || echo ', "huge_pages": "None"')"
  check $e-create is 204 $e PUT /snapshot/create '{"snapshot_path": "state0", "mem_file_path": "full"}'
  echo "$e: the file took $before KiB and takes $(kib memory)"
  check $e-leaves-holes test $(kib memory) -lt $((before + 1024))
  check $e-sparse test $(kib full) -lt $((before + 1024))
  check $e-same-memory alike 32 memory full
  eval "kill \$pid_$e"; rm full

  # Whatever a list says, the guest goes on the same.
  head -c 5000 /dev/urandom > list.noise
  all_written 1 > list.other
  all_written $(($(wc -c < memory) / 4096)) > list.all
  rm -f list.pipe; mkfifo list.pipe
  for kind in good all noise other pipe missing; do
    e=$kind$cpus; rm -f v.sock; run $e
    check $e-load load $e state3 true ", \"working_set_path\": \"list.$kind\""
    # Perhaps while it still copies what the list names.
    pause $e; resume $e
    finish $e
    check $e-goes-on goes_on $e $c $second
    want=1; case $kind in all) want=0;; good) [ ! -e /proc/self/pagemap ] || want=0;; esac
    check $e-warns test $(grep -c 'ignoring the working set' $e.err) = $want
  done

  # The nested host's kernel has no userfaultfd, so this waits for one that has.
  [ ! -e /proc/sys/vm/unprivileged_userfaultfd ] || uffd uffd$cpus state3
done

# On x86-64, a guest with RAM on both sides of the hole below 4 GiB.
if [ -e vm3.json ]; then
  # Two memory files of this size don't fit in the temporary file system.
  use_tap 0; track=true; rm -f v.sock memory; ln -s /guest/memory1 memory
  run original2 --config-file vm3.json
  $VSOCK call ./v.sock 1000000 8 70 & call=$!
  # The guest has done nearly nothing yet, so the second snapshot has to add
  # whatever the devices and the guest write from here on.
  pause original2
  create original2 Full state4
  resume original2
  check high-counts wait_for 'count 0 5' original2.log
  wait $call
  pause original2
  create original2 Diff state4
  resume original2
  # The guest has read all its device queues by now, so from here on only the
  # monitor knows what it writes there. The balloon has news every second.
  sleep 2
  # Frames would still reach the guest's memory while it is paused.
  ip link set tap0 down
  pause original2; before=$bytes
  create original2 Diff state4
  ln -sf /guest/memory2 memory
  create original2 Full state5
  # Each snapshot tells the guest that its vsock connections ended, so the page
  # where the device counts such news may differ.
  check high-diff-is-complete sh -c 'cmp -l /guest/memory1 /guest/memory2 | awk "{ pages[int((\$1 - 1) / 4096)] } END { for (p in pages) { n++; print p }; exit n > 1 }"'
  ip link set tap0 up
  kill -9 $pid_original2
  sleep 4
  rm -f v.sock; run high
  check high-load load high state4 true
  finish high
  check high-goes-on goes_on high original2 $before
  # Guest time normally stands still between the two, but can catch up.
  rm -f v.sock; run late
  check late-load load late state4 true ', "clock_realtime": true'
  finish late
  check late-goes-on goes_on late original2 $before
  check late-caught-up grep -a time-jump late.log
  [ ! -e /proc/sys/vm/unprivileged_userfaultfd ] || uffd highuffd state4
fi
kill $echo1 $echo2

# reject NAME ERROR STATE MEMORY [MORE]: the load fails, and so does the process.
reject() {
  run rejected
  check $1 refused "Load snapshot error: Failed to restore from snapshot: $2" rejected PUT /snapshot/load \
    "{\"snapshot_path\": \"$3\", \"mem_backend\": {\"backend_path\": \"$4\", \"backend_type\": \"File\"}${5:-}}"
  code=0; wait $pid_rejected || code=$?
  check $1-ends test $code = 1
}
rm -f v.sock
{ head -c 1000 state3; printf 'XX'; tail -c +1003 state3; } > state.bad
reject corrupted-state 'Failed to get snapshot state from file: Failed to load snapshot state from file: CRC validation failed' state.bad memory
head -c 1000 state3 > state.bad
reject truncated-state 'Failed to get snapshot state from file: Failed to load snapshot state from file' state.bad memory
reject missing-state 'Failed to get snapshot state from file: Failed to open snapshot file: No such file or directory (os error 2)' nothing memory
reject state-is-not-memory 'Failed to get snapshot state from file: Failed to load snapshot state from file' disk.img memory
head -c 65536 memory > memory.bad
reject short-memory 'Failed to load guest memory: Error creating guest memory from file' state3 memory.bad
reject missing-memory 'Failed to load guest memory: Error creating guest memory from file: Failed to load guest memory: No such file or directory (os error 2)' state3 nothing
reject unknown-drive 'Failed to get snapshot state from file: Unknown Block Device.' state3 memory ', "drive_overrides": [{"drive_id": "x", "path_on_host": "y"}]'
run late
check configured is 204 late PUT /machine-config '{"vcpu_count": 1, "mem_size_mib": 128}'
check load-after-configuring refused 'Load snapshot error: Loading a microVM snapshot not allowed after configuring boot-specific resources.' late PUT /snapshot/load '{"snapshot_path": "state3", "mem_file_path": "memory"}'
kill $pid_late
check version sh -c "[ \"\$($BLOODVM --snapshot-version)\" = \"\$($BLOODVM --describe-snapshot state3)\" ]"
echo finished
