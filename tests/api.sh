#!/bin/sh
# Drives a real guest on this machine through the API socket: configuration,
# misbehaving clients, start, pause and resume, a live disk change, metrics and the power button.
# Needs .build/bloodvm (tools/build-mac.sh) and the downloads in .assets.
set -eu
cd "$(dirname -- "$0")/.."
. tools/arch.sh
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
python3 -I tests/guest/boot-timer.py "$work/boot-timer"
python3 -I tools/nested/mkcpio.py "$work/initrd" bin=@dir dev=@dir proc=@dir sys=@dir tmp=@dir \
  dev/console=@node:5:1 bin/busybox="$BUSYBOX" bin/boot-timer="$work/boot-timer" init=tests/guest/init
python3 -I tests/config.py "$work" x x 4 > /dev/null
head -c 1024 /dev/zero > "$work/small.img"
fail=0
check() { name=$1; shift; if "$@"; then echo "ok $name"; else echo "not ok $name"; fail=1; fi; }
# request METHOD PATH [BODY]: prints the status and the body.
request() { curl -s -m 10 --unix-socket "$work/sock" -X "$1" "http://localhost$2" -w '%{http_code}' ${3:+-d "$3"}; }
is() { want=$1; shift; got=$(request "$@"); [ "$got" = "$want" ] || { echo "got: $got"; false; }; }
cpu_ms() { ps -o time= -p $vm | awk -F'[:.]' '{ print ($1 * 60 + $2) * 1000 + $3 * 10 }'; }
wait_for() { for _ in $(seq 100); do grep -aq "$1" "$2" && return; sleep 0.1; done; false; }

.build/bloodvm --api-sock "$work/sock" --id test-vm --boot-timer --log-path "$work/log" --show-level --metrics-path "$work/metrics" \
  < /dev/null > "$work/out" 2>&1 & vm=$!
( sleep 60; kill $vm ) > /dev/null 2>&1 & timer=$!
for _ in $(seq 50); do [ -S "$work/sock" ] && break; sleep 0.1; done

check info is '{"id":"test-vm","state":"Not started","vmm_version":"0.1.0","app_name":"BloodVM"}200' GET /
check start-needs-kernel is '{"fault_message":"Start microvm error: Cannot start microvm without kernel configuration."}400' PUT /actions '{"action_type": "InstanceStart"}'
check not-running is '{"fault_message":"The requested operation is not supported before starting the microVM."}400' PATCH /vm '{"state": "Paused"}'
python3 -I tests/hostile-clients.py "$work/sock" $vm || fail=1
check balloon is 204 PUT /balloon '{"amount_mib": 64, "deflate_on_oom": true}'
too_small='{"fault_message":"Machine config error: The memory size (MiB) is smaller than the previously set balloon device target size."}400'
check memory-below-balloon is "$too_small" PATCH /machine-config '{"mem_size_mib": 63}'
check machine-below-balloon is "$too_small" PUT /machine-config '{"vcpu_count": 1, "mem_size_mib": 63}'
check memory-above-balloon is 204 PATCH /machine-config '{"mem_size_mib": 64}'
check no-balloon is 204 PUT /balloon '{"amount_mib": 0, "deflate_on_oom": true}'
# refused CONFIG WHY: a configuration file must fail to start for that reason.
refused() {
  echo "$1" > "$work/bad.json"
  ! .build/bloodvm --no-api --config-file "$work/bad.json" < /dev/null > "$work/refusal" 2>&1 && grep -q "$2" "$work/refusal" || { cat "$work/refusal"; false; }
}
source="\"drives\": [], \"boot-source\": {\"kernel_image_path\": \"$PWD/.assets/guest/vmlinux-6.1.188\"}"
check file-needs-cpus refused "{$source, \"machine-config\": {\"mem_size_mib\": 128}}" 'missing field `vcpu_count`'
check file-needs-memory refused "{$source, \"machine-config\": {\"vcpu_count\": 1}}" 'missing field `mem_size_mib`'
check file-unknown-field refused "{$source, \"machine-config\": {\"vcpu_count\": 1, \"mem_size_mib\": 128, \"cpus\": 2}}" 'unknown field `cpus`'
check file-cpu-template refused "{$source, \"machine-config\": {\"vcpu_count\": 1, \"mem_size_mib\": 128, \"cpu_template\": \"V1N1\"}}" cpu_template
many=$(for i in $(seq 93); do printf '{"drive_id": "d%d", "is_root_device": false, "is_read_only": true, "path_on_host": "%s"},' $i "$work/small.img"; done)
check too-many-devices refused "{\"drives\": [${many%,}], ${source#*, }}" 'more devices than interrupt lines'
check machine is 204 PUT /machine-config '{"vcpu_count": 4, "mem_size_mib": 256}'
check bad-kernel is 204 PUT /boot-source "{\"kernel_image_path\": \"$work/small.img\"}"
check bad-kernel-refused [ "$(request PUT /actions '{"action_type": "InstanceStart"}' | tail -c 3)" = 400 ]
check kernel is 204 PUT /boot-source "{\"kernel_image_path\": \"$PWD/.assets/guest/vmlinux-6.1.188\", \"initrd_path\": \"$work/initrd\", \"boot_args\": \"console=ttyS0 reboot=k panic=1 quiet t.cpus=4 t.wait=30 t.resized=2 t.spin=1\"}"
check scratch-drive is 204 PUT /drives/data "{\"drive_id\": \"data\", \"is_root_device\": false, \"path_on_host\": \"$work/disk.img\"}"
check root-drive is 204 PUT /drives/root "{\"drive_id\": \"root\", \"is_root_device\": true, \"is_read_only\": true, \"path_on_host\": \"$work/disk.img\"}"
check entropy is 204 PUT /entropy '{}'
check serial is 204 PUT /serial "{\"serial_out_path\": \"$work/serial\"}"
check start is 204 PUT /actions '{"action_type": "InstanceStart"}'
check guest-up wait_for 'guest waiting' "$work/serial"
check boot-timer wait_for 'Guest-boot-time' "$work/log"

# All vCPUs spin now, so a pause that works stops the clock of this process.
sleep 1; before=$(cpu_ms); sleep 1; check busy [ $(( $(cpu_ms) - before )) -gt 1500 ]
check pause is 204 PATCH /vm '{"state": "Paused"}'
check pause-again is 204 PATCH /vm '{"state": "Paused"}'
check paused [ "$(request GET / | cut -d'"' -f8)" = Paused ]
before=$(cpu_ms); sleep 1; check idle [ $(( $(cpu_ms) - before )) -lt 100 ]
check config-while-paused [ "$(request GET /vm/config | tail -c 3)" = 200 ]
check resume is 204 PATCH /vm '{"state": "Resumed"}'
before=$(cpu_ms); sleep 1; check busy-again [ $(( $(cpu_ms) - before )) -gt 1500 ]
for _ in $(seq 50); do request PATCH /vm '{"state": "Paused"}'; request PATCH /vm '{"state": "Resumed"}'; done > "$work/many"
check pause-often [ "$(tr -d '\n' < "$work/many" | sed 's/204//g')" = "" ]

check disk-change is 204 PATCH /drives/data "{\"drive_id\": \"data\", \"path_on_host\": \"$work/small.img\"}"
check flush is 204 PUT /actions '{"action_type": "FlushMetrics"}'
check power-button is 204 PUT /actions '{"action_type": "SendCtrlAltDel"}'
rc=0; wait $vm || rc=$?
check exit-status [ $rc = 0 ]
{ kill $timer; wait $timer; } 2>/dev/null || true
tr -d '\r' < "$work/serial" | grep -aE '^(ok|not ok) ' | sed 's/^/[guest] /'
grep -aq '^guest done' "$work/serial" && ! grep -aq '^not ok' "$work/serial" || fail=1
check metrics python3 -I - "$work/metrics" <<'P'
import json, sys
lines = [json.loads(l) for l in open(sys.argv[1])]
total = lambda g, k: sum(l.get(g, {k: 0})[k] for l in lines)
assert len(lines) >= 3
assert total("uart", "write_count") > 100 and total("vcpu", "exit_mmio_write") > 100
assert lines[-1]["block"]["read_bytes"] == lines[-1]["block_root"]["read_bytes"] + lines[-1]["block_data"]["read_bytes"]
assert total("block", "read_count") > 0
assert total("entropy", "entropy_bytes") >= 512 and total("gpio_pl061", "interrupt_count") == 1
assert total("block_data", "update_count") == 1 and total("put_api_requests", "actions_count") == 5
P
if [ $fail = 0 ]; then echo PASS; else echo FAIL; tail -5 "$work/log" "$work/out" "$work/serial"; exit 1; fi
